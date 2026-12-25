import asyncio
import contextlib
import json
import os
import secrets
import signal
import sys
from pathlib import Path

import pytest
from websockets.asyncio.server import serve
from websockets.datastructures import Headers
from websockets.exceptions import InvalidStatus
from websockets.http11 import Response

import tildeck_agent
from tildeck_agent import CONNECTED, Agent, Configuration, ConfigurationError, explain

SECONDS = 20


@pytest.fixture(autouse=True)
def short_delays(monkeypatch):
    monkeypatch.setattr(tildeck_agent, "backoff", lambda **_: iter(lambda: 0.05, None))


def settings(**changed):
    return {
        "TILDECK_SERVER": "https://sync.example.test",
        "TILDECK_AGENT_TOKEN": secrets.token_urlsafe(32),
        "TILDECK_ALLOW": "192.168.1.10:22",
        **changed,
    }


async def until(condition):
    async with asyncio.timeout(SECONDS):
        while not condition():
            await asyncio.sleep(0.01)


@contextlib.asynccontextmanager
async def running(environment):
    task = asyncio.create_task(Agent(Configuration.read(environment)).run())
    try:
        yield
    finally:
        task.cancel()
        await asyncio.wait([task])


class Server:
    def __init__(self):
        self.lines, self.said, self.paths, self.headers = [], [], [], []
        self.streams = asyncio.Queue()

    async def serve(self, connection):
        self.paths.append(connection.request.path)
        self.headers.append(connection.request.headers)
        if connection.request.path != "/api/relay/agent":
            self.streams.put_nowait(connection)
            await connection.wait_closed()
            return
        self.lines.append(connection)
        async for message in connection:
            if json.loads(message) != {"status": "alive"}:
                self.said.append(json.loads(message))

    async def ask(self, host, port, stream="8d8ac610-566d-4ef0-9c22-186b2a5ed793"):
        await self.lines[-1].send(json.dumps({"stream": stream, "host": host, "port": port}))


@contextlib.asynccontextmanager
async def listening(handler, **options):
    async with serve(handler, "127.0.0.1", 0, **options) as listener:
        yield f"http://127.0.0.1:{listener.sockets[0].getsockname()[1]}"


def test_the_list_holds_single_addresses_with_their_ports():
    read = Configuration.read(settings(TILDECK_ALLOW=" 10.0.0.5:22, NAS.lan:2222,,[FD00::10]:22 "))
    assert read.allowed == {("10.0.0.5", 22), ("nas.lan", 2222), ("fd00::10", 22)}
    assert read.server == "wss://sync.example.test"


@pytest.mark.parametrize(
    "entry",
    [
        "10.0.0.5",
        "10.0.0.0/24:22",
        "10.0.0.*:22",
        "10.0.0.1-9:22",
        "10.0.0.5:0",
        "10.0.0.5:65536",
        "10.0.0.5:22-25",
        "10.0.0:22",
        "10.0.0.256:22",
        "010.0.0.5:22",
        "*:22",
        ":22",
        "fd00::10:22",
        "[fd00::zz]:22",
        "[10.0.0.5]:22",
        "user@nas.lan:22",
        "ssh://nas.lan:22",
    ],
)
def test_anything_else_in_the_list_is_refused(entry):
    with pytest.raises(ConfigurationError) as refused:
        Configuration.read(settings(TILDECK_ALLOW=f"10.0.0.9:22,{entry}"))
    assert entry in str(refused.value)


@pytest.mark.parametrize(
    "changed",
    [
        {"TILDECK_ALLOW": ""},
        {"TILDECK_ALLOW": " , "},
        {"TILDECK_AGENT_TOKEN": ""},
        {"TILDECK_AGENT_TOKEN": "change-me"},
        {"TILDECK_AGENT_TOKEN": "short"},
        {"TILDECK_AGENT_TOKEN": "two words " * 5},
        {"TILDECK_SERVER": ""},
        {"TILDECK_SERVER": "sync.example.test"},
        {"TILDECK_SERVER": "http://sync.example.test"},
        {"TILDECK_SERVER": "http://127.0.0.1.example.test"},
        {"TILDECK_SERVER": "wss://sync.example.test"},
        {"TILDECK_SERVER": "https://sync.example.test/tildeck"},
        {"TILDECK_SERVER": "https://user@sync.example.test"},
        {"TILDECK_SERVER": "https://sync.example.test:port"},
    ],
)
def test_a_missing_or_unsafe_setting_is_refused(changed):
    with pytest.raises(ConfigurationError) as refused:
        Configuration.read(settings(**changed))
    (name, value) = next(iter(changed.items()))
    assert name in str(refused.value)
    assert name != "TILDECK_AGENT_TOKEN" or not value.strip() or value == "change-me" or value not in str(refused.value)


def test_the_token_does_not_show_when_the_configuration_is_printed():
    environment = settings()
    assert environment["TILDECK_AGENT_TOKEN"] not in repr(Configuration.read(environment))


@pytest.mark.parametrize("server", ["http://127.0.0.1:8080", "http://localhost:8080", "http://[::1]:8080"])
def test_plain_http_is_for_this_machine_only(server):
    assert Configuration.read(settings(TILDECK_SERVER=server)).server == server.replace("http", "ws")


async def test_only_a_listed_address_is_reached():
    reached = []

    async def machine(reader, writer):
        reached.append(True)
        writer.write(b"SSH-2.0-test")
        assert await reader.read(100) == b"hello"
        writer.close()

    listener = await asyncio.start_server(machine, "127.0.0.1", 0)
    port = listener.sockets[0].getsockname()[1]
    server = Server()
    async with listening(server.serve) as address:
        environment = settings(TILDECK_SERVER=address, TILDECK_ALLOW=f"127.0.0.1:{port},127.0.0.1:1")
        async with running(environment):
            await until(lambda: server.lines)
            for host, asked in (
                ("localhost", port),
                ("127.0.0.1", port + 1),
                ("127.1", port),
                ("127.0.0.1:22", port),
            ):
                await server.ask(host, asked)
            await until(lambda: len(server.said) == 4)
            assert {refusal["error"] for refusal in server.said} == {"relay_address_not_allowed"}
            assert reached == []

            await server.ask("127.0.0.1", 1)
            await until(lambda: len(server.said) == 5)
            assert server.said[-1]["error"] == "relay_address_unreachable"

            stream = "00000000-0000-4000-8000-000000000001"
            await server.ask("127.0.0.1", port, stream)
            async with asyncio.timeout(SECONDS):
                passage = await server.streams.get()
                assert await passage.recv() == b"SSH-2.0-test"
                await passage.send(b"hello")
                await passage.wait_closed()
            assert passage.request.path == f"/api/relay/streams/{stream}"
            token = f"Bearer {environment['TILDECK_AGENT_TOKEN']}"
            assert {headers["Authorization"] for headers in server.headers} == {token}
    listener.close()


async def test_a_message_the_agent_does_not_understand_is_ignored():
    server = Server()
    async with listening(server.serve) as address, running(settings(TILDECK_SERVER=address)):
        await until(lambda: server.lines)
        for unknown in (
            "not json",
            "[]",
            "{}",
            '{"stream": "x", "host": "10.0.0.1", "port": "22"}',
            b"\xff",
            "[" * 60_000,
        ):
            await server.lines[0].send(unknown)
        await server.ask("10.0.0.1", 22)
        await until(lambda: server.said)
    assert len(server.lines) == 1 and len(server.said) == 1


async def test_the_agent_returns_after_a_restart_and_after_every_refusal():
    server = Server()
    answers = [
        Response(302, "Found", Headers(Location="https://elsewhere.example.test/"), b""),
        Response(401, "Unauthorized", Headers(), b'{"error":"unauthorized"}'),
        Response(403, "Forbidden", Headers(), b""),
        Response(502, "Bad Gateway", Headers(), b"<html>"),
    ]

    async with listening(server.serve, process_request=lambda *_: answers.pop() if answers else None) as address:
        async with running(settings(TILDECK_SERVER=address)):
            await until(lambda: server.lines and CONNECTED.exists())
            assert not answers
            await server.lines[0].close(1012)
            await until(lambda: not CONNECTED.exists())
            await until(lambda: len(server.lines) == 2 and CONNECTED.exists())
    assert not CONNECTED.exists()


async def failure_of(status, body, location=None):
    headers = Headers(Location=location) if location else Headers()
    response = Response(status, "", headers, body)
    async with listening(lambda _: None, process_request=lambda *_: response) as address:
        try:
            async with Agent(Configuration.read(settings(TILDECK_SERVER=address)))._open("agent", 20):
                raise AssertionError("the server refused, so the agent must not be connected")
        except Exception as failure:  # noqa: BLE001
            return explain(failure)


@pytest.mark.parametrize(
    ("status", "body", "words"),
    [
        (401, b'{"error":"unauthorized"}', "refused this agent's token"),
        (403, b'{"error":"account_disabled"}', "is disabled"),
        (403, b'{"error":"relay_disabled"}', "turned off on this server"),
        (429, b'{"error":"relay_too_many_connections"}', "too many connections"),
        (403, b'{"error":"something_new"}', "something_new"),
        (403, b"", "has no relay (403): update it"),
        (404, b"<html>", "proxy in front of the server must pass them on"),
        (502, b"<html>", "HTTP status 502"),
        (502, b"[" * 100_000, "HTTP status 502"),
    ],
)
async def test_the_log_says_why_the_server_refused(status, body, words):
    assert words in await failure_of(status, body)


def test_a_failure_without_words_is_named():
    assert explain(TimeoutError()).endswith("TimeoutError")


async def test_a_dial_that_fails_without_words_is_named_in_the_log(monkeypatch, caplog):
    async def fail(*_):
        raise TimeoutError

    server = Server()
    async with listening(server.serve) as address:
        async with running(settings(TILDECK_SERVER=address)):
            await until(lambda: server.lines)
            monkeypatch.setattr(asyncio, "open_connection", fail)
            await server.ask("192.168.1.10", 22)
            await until(lambda: server.said)
    assert "Could not reach 192.168.1.10 port 22: TimeoutError" in caplog.text


async def test_the_words_of_a_server_stay_in_one_line_of_the_log(caplog):
    answer = Response(403, "Forbidden", Headers(), json.dumps({"error": "one\ntwo\x1b[2J"}).encode())
    async with listening(lambda _: None, process_request=lambda *_: answer) as address:
        async with running(settings(TILDECK_SERVER=address)):
            await until(lambda: any("one" in message for message in caplog.messages))
    told = next(message for message in caplog.messages if "one" in message)
    assert told.isprintable() and "two" in told


async def test_the_words_of_a_refused_stream_stay_in_one_line_of_the_log(caplog):
    answer = Response(403, "Forbidden", Headers(), json.dumps({"error": "one\ntwo\x1b[2J"}).encode())

    def refuse_streams(_, request):
        return answer if "/streams/" in request.path else None

    listener = await asyncio.start_server(lambda *_: None, "127.0.0.1", 0)
    port = listener.sockets[0].getsockname()[1]
    server = Server()
    async with listener, listening(server.serve, process_request=refuse_streams) as address:
        async with running(settings(TILDECK_SERVER=address, TILDECK_ALLOW=f"127.0.0.1:{port}")):
            await until(lambda: server.lines)
            await server.ask("127.0.0.1", port)
            await until(lambda: any("one" in message for message in caplog.messages))
    told = next(message for message in caplog.messages if "one" in message)
    assert told.isprintable() and "two" in told


async def test_a_request_beyond_the_most_is_dropped(monkeypatch):
    monkeypatch.setattr(tildeck_agent, "MOST_REQUESTS", 1)
    accepted = []

    async def machine(reader, writer):
        accepted.append(writer)

    listener = await asyncio.start_server(machine, "127.0.0.1", 0)
    port = listener.sockets[0].getsockname()[1]
    server = Server()
    async with listening(server.serve) as address:
        agent = Agent(Configuration.read(settings(TILDECK_SERVER=address, TILDECK_ALLOW=f"127.0.0.1:{port}")))
        task = asyncio.create_task(agent.run())
        await until(lambda: server.lines)
        await server.ask("127.0.0.1", port)
        async with asyncio.timeout(SECONDS):
            passage = await server.streams.get()
        await server.ask("127.0.0.1", port + 1, "dropped")
        await (await server.lines[0].ping())
        await passage.close()
        await until(lambda: not agent._serving)
        await server.ask("127.0.0.1", port + 1, "served")
        await until(lambda: server.said)
        assert [refusal["stream"] for refusal in server.said] == ["served"]
        task.cancel()
        await asyncio.wait([task])
    for writer in accepted:
        writer.close()
    listener.close()


async def test_a_redirect_is_reported_and_not_followed():
    visited = []

    async def elsewhere(connection):
        visited.append(connection.request.path)

    async with listening(elsewhere) as other:
        assert "final address in TILDECK_SERVER" in await failure_of(302, b"", other.replace("http", "ws"))
    assert visited == []


def test_an_explanation_never_holds_a_header():
    refused = InvalidStatus(Response(401, "", Headers({"X-Private": "value"}), b""))
    assert "value" not in explain(refused)


async def start(environment):
    program = Path(tildeck_agent.__file__)
    return await asyncio.create_subprocess_exec(
        sys.executable,
        program,
        env={"PATH": os.environ["PATH"], **environment},
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )


async def test_the_program_refuses_to_start_without_its_settings():
    process = await start({})
    async with asyncio.timeout(SECONDS):
        _, err = await process.communicate()
    assert process.returncode == 1
    assert err.decode().startswith("Refusing to start: TILDECK_SERVER") and "Traceback" not in err.decode()


async def test_the_program_stops_at_once_when_asked_and_logs_no_token():
    server = Server()
    async with listening(server.serve) as address:
        environment = settings(TILDECK_SERVER=address)
        process = await start(environment)
        await until(lambda: server.lines and CONNECTED.exists())
        process.send_signal(signal.SIGTERM)
        async with asyncio.timeout(5):
            out, err = await process.communicate()
    assert process.returncode == 0 and err == b""
    assert b"Connected to" in out and environment["TILDECK_AGENT_TOKEN"].encode() not in out
    assert not CONNECTED.exists()
