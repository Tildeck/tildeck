import asyncio
import hashlib
import json
import logging
import secrets
from contextlib import asynccontextmanager

import pytest
import uvicorn
from asyncpg import CannotConnectNowError
from sqlalchemy import select
from sqlalchemy.exc import OperationalError
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed, InvalidStatus

from app import relay
from app.db import async_session
from app.main import app
from app.models import AuditEntry
from app.relay import hub
from app.routers import relay as relay_routes
from tests.test_account_races import collected, stored
from tests.test_accounts import H, Keys, b64, bearer, kdf, mail, register, sealed, verify  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_sync import signed_up
from tests.test_totp_requirement import move, require  # noqa: F401
from tests.tildeck_agent import Agent, Configuration

SECONDS = 20


@pytest.fixture(autouse=True)
def fresh_limits():
    relay_routes.limiter.reset()


@pytest.fixture
async def server():
    async with serving() as address:
        yield address


@asynccontextmanager
async def serving(lifespan="off", port=0):
    running = uvicorn.Server(
        uvicorn.Config(
            app,
            host="127.0.0.1",
            port=port,
            lifespan=lifespan,
            log_config=None,
            proxy_headers=False,
            ws_per_message_deflate=False,
            ws_max_size=65536,
            ws_ping_timeout=600,
        )
    )
    task = asyncio.create_task(running.serve())
    await until(lambda: running.started)
    try:
        yield f"127.0.0.1:{running.servers[0].sockets[0].getsockname()[1]}"
    finally:
        running.should_exit = True
        await asyncio.wait_for(task, SECONDS)


class Machine:
    def __init__(self):
        self.port = 0
        self.connections = 0
        self.open = 0
        self.received = b""

    async def echo(self, reader, writer):
        self.connections += 1
        self.open += 1
        try:
            while data := await reader.read(65536):
                self.received += data
                if data == b"bye":
                    return
                writer.write(data)
                await writer.drain()
        finally:
            self.open -= 1
            writer.close()


@asynccontextmanager
async def listening(handler):
    listener = await asyncio.start_server(handler, "127.0.0.1", 0)
    try:
        yield listener.sockets[0].getsockname()[1]
    finally:
        listener.close()


@pytest.fixture
async def machine():
    echo = Machine()
    async with listening(echo.echo) as port:
        echo.port = port
        yield echo


async def until(condition):
    async with asyncio.timeout(SECONDS):
        while not condition():
            await asyncio.sleep(0.01)


async def add_agent(client, auth, name="Office"):
    res = await client.post("/api/relay/agents", json={"name": name}, headers=auth)
    assert res.status_code == 201, res.status_code
    return res.json()["agent"]["id"], res.json()["token"]


@asynccontextmanager
async def agent_running(server, agent, *ports):
    agent_id, token = agent
    configuration = Configuration.read(
        {
            "TILDECK_SERVER": f"http://{server}",
            "TILDECK_AGENT_TOKEN": token,
            "TILDECK_ALLOW": ",".join(f"127.0.0.1:{port}" for port in ports),
        }
    )
    task = asyncio.create_task(Agent(configuration).run())
    try:
        await until(lambda: hub.is_online(agent_id))
        yield agent_id
    finally:
        task.cancel()
        await asyncio.wait([task])
        await until(lambda: not hub.is_online(agent_id))


def open_socket(server, path, auth, **options):
    return connect(f"ws://{server}/api/relay/{path}", additional_headers=auth, compression=None, proxy=None, **options)


def agent_auth(agent):
    return {"Authorization": f"Bearer {agent[1]}"}


async def answer_to(socket, agent_id, port, host="127.0.0.1"):
    await socket.send(json.dumps({"agent_id": agent_id, "host": host, "port": port}))
    return await next_message(socket)


async def next_message(socket):
    async with asyncio.timeout(SECONDS):
        return json.loads(await socket.recv(decode=True))


async def refusal(server, auth, agent_id, port, host="127.0.0.1"):
    async with open_socket(server, "connect", auth) as socket:
        answer = await answer_to(socket, agent_id, port, host)
        await ended(socket)
        return answer


async def ended(socket):
    async with asyncio.timeout(SECONDS):
        with pytest.raises(ConnectionClosed):
            await socket.recv()


@asynccontextmanager
async def passage(server, auth, agent_id, port, **options):
    async with open_socket(server, "connect", auth, **options) as socket:
        assert await answer_to(socket, agent_id, port) == {"status": "connected"}
        yield socket


async def echoes(socket, data=b"ping"):
    await socket.send(data)
    back = b""
    async with asyncio.timeout(SECONDS):
        while len(back) < len(data):
            back += await socket.recv()
    return back == data


async def activity(*actions):
    async with async_session() as session:
        rows = await session.scalars(select(AuditEntry).where(AuditEntry.action.in_(actions)).order_by(AuditEntry.id))
        return [(row.action, row.actor, row.source, row.entity_id, row.new_value or row.old_value) for row in rows]


async def test_an_agent_is_added_listed_and_removed(client, mail):  # noqa: F811
    auth = await signed_up(client, mail)
    agent_id, token = await add_agent(client, auth, "  Office  ")
    [listed] = (await client.get("/api/relay/agents", headers=auth)).json()
    assert (listed["id"], listed["name"], listed["online"], listed["last_seen_at"]) == (agent_id, "Office", False, None)
    assert token not in str(listed)
    message = mail.sent[-1]
    assert message.subject == "A relay agent was added to your Tildeck account"
    assert '"Office"' in message.body and '"Laptop"' in message.body and token not in message.body

    other = await signed_up(client, mail, "other@example.test")
    assert (await client.get("/api/relay/agents", headers=other)).json() == []
    foreign = await client.delete(f"/api/relay/agents/{agent_id}", headers=other)
    assert (foreign.status_code, foreign.json()) == (404, {"error": "relay_agent_not_found"})

    assert (await client.delete(f"/api/relay/agents/{agent_id}", headers=auth)).status_code == 204
    assert (await client.get("/api/relay/agents", headers=auth)).json() == []
    assert [(e[0], e[1], e[3], e[4]) for e in await activity("relay_agent_added", "relay_agent_removed")][-2:] == [
        ("relay_agent_added", "user@example.test", agent_id, "Office"),
        ("relay_agent_removed", "user@example.test", agent_id, "Office"),
    ]


async def test_an_account_has_at_most_ten_agents(client, mail):  # noqa: F811
    auth = await signed_up(client, mail)
    for number in range(10):
        await add_agent(client, auth, f"Site {number}")
    res = await client.post("/api/relay/agents", json={"name": "One more"}, headers=auth)
    assert (res.status_code, res.json()) == (409, {"error": "relay_too_many_agents"})


async def test_an_account_that_cannot_sync_cannot_add_an_agent(client, mail):  # noqa: F811
    token = await register(client, Keys("new@example.test"))
    res = await client.post("/api/relay/agents", json={"name": "Office"}, headers=bearer(token))
    assert (res.status_code, res.json()) == (403, {"error": "email_not_verified"})
    res = await client.post("/api/relay/agents", json={"name": " "}, headers=bearer(token))
    assert (res.status_code, res.json()) == (422, {"error": "invalid_request"})


async def test_bytes_go_both_ways_and_either_side_ends_the_other(client, mail, server, machine):  # noqa: F811
    auth = await signed_up(client, mail)
    async with agent_running(server, await add_agent(client, auth), machine.port) as agent_id:
        [listed] = (await client.get("/api/relay/agents", headers=auth)).json()
        assert listed["online"] is True and listed["last_seen_at"] is not None

        async with passage(server, auth, agent_id, machine.port) as socket:
            assert await echoes(socket, secrets.token_bytes(60_000))
        await until(lambda: machine.open == 0)

        async with passage(server, auth, agent_id, machine.port) as socket:
            await socket.send(b"bye")
            await ended(socket)
    assert machine.connections == 2


async def test_every_connection_and_refused_address_is_in_the_activity_log(client, mail, server, machine, caplog):  # noqa: F811
    caplog.set_level(logging.INFO, logger="uvicorn.error")
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    async with agent_running(server, agent, machine.port) as agent_id:
        async with passage(server, auth, agent_id, machine.port):
            entries = await activity("relay_connected")
            assert entries[-1] == (
                "relay_connected",
                "user@example.test",
                "user",
                agent_id,
                f"Laptop > Office > 127.0.0.1:{machine.port}",
            )
        assert await refusal(server, auth, agent_id, 1) == {"error": "relay_address_not_allowed"}
        assert (await activity("relay_refused"))[-1][4] == "Laptop > Office > 127.0.0.1:1"
    assert "/api/relay/connect" in caplog.text and "/api/relay/streams/" in caplog.text
    for private in (agent[1], auth["Authorization"], f":{machine.port}"):
        assert private not in caplog.text


@pytest.mark.parametrize("failure", [OperationalError("", {}, Exception()), CannotConnectNowError()])
async def test_a_connection_that_cannot_be_logged_is_refused(client, mail, server, machine, monkeypatch, failure):  # noqa: F811
    auth = await signed_up(client, mail)
    async with agent_running(server, await add_agent(client, auth), machine.port) as agent_id:

        def fail(*args, **kwargs):
            raise failure

        monkeypatch.setattr(relay_routes.audit, "record", fail)
        assert await refusal(server, auth, agent_id, machine.port) == {"error": "database_unavailable"}
        await until(lambda: machine.open == 0)
    assert machine.received == b""


async def test_addresses_outside_the_list_and_dead_machines_are_told_apart(client, mail, server, machine):  # noqa: F811
    auth = await signed_up(client, mail)
    async with listening(machine.echo) as unlisted:
        async with listening(machine.echo) as closed:
            pass
        async with agent_running(server, await add_agent(client, auth), machine.port, closed) as agent_id:
            assert await refusal(server, auth, agent_id, unlisted) == {"error": "relay_address_not_allowed"}
            not_the_listed_name = await refusal(server, auth, agent_id, machine.port, "localhost")
            assert not_the_listed_name == {"error": "relay_address_not_allowed"}
            assert await refusal(server, auth, agent_id, closed) == {"error": "relay_address_unreachable"}
    assert machine.connections == 0


@pytest.mark.parametrize(
    "target",
    ["", "[]", '{"agent_id": "x", "host": "a b", "port": 22}', '{"agent_id": "x", "host": "a", "port": 0}', b"\x00"],
)
async def test_a_malformed_target_is_refused(client, mail, server, target):  # noqa: F811
    auth = await signed_up(client, mail)
    async with open_socket(server, "connect", auth) as socket:
        await socket.send(target)
        assert await next_message(socket) == {"error": "invalid_request"}


async def test_a_device_reaches_only_agents_of_its_own_account(client, mail, server, machine):  # noqa: F811
    owner = await signed_up(client, mail)
    stranger = await signed_up(client, mail, "stranger@example.test")
    async with agent_running(server, await add_agent(client, owner), machine.port) as agent_id:
        assert await refusal(server, stranger, agent_id, machine.port) == {"error": "relay_agent_not_found"}
        assert await refusal(server, owner, "no-such-agent", machine.port) == {"error": "relay_agent_not_found"}
    assert await refusal(server, owner, agent_id, machine.port) == {"error": "relay_agent_offline"}
    assert machine.connections == 0


async def first_words(server, auth):
    async with open_socket(server, "connect", auth) as socket:
        words = await next_message(socket)
        await ended(socket)
        return words


async def test_who_may_sync_may_connect_and_nobody_else(client, mail, server, monkeypatch, move):  # noqa: F811
    assert await first_words(server, {"Tildeck-Protocol": "1"}) == {"error": "unauthorized"}
    assert await first_words(server, bearer(secrets.token_urlsafe(32))) == {"error": "unauthorized"}
    auth = await signed_up(client, mail)
    assert await first_words(server, {**auth, "Tildeck-Protocol": "2"}) == {"error": "unsupported_protocol"}
    unverified = bearer(await register(client, Keys("new@example.test")))
    assert await first_words(server, unverified) == {"error": "email_not_verified"}
    move(minutes=1)
    await require(monkeypatch)
    move(days=60)
    assert await first_words(server, auth) == {"error": "totp_setup_required"}


async def test_each_token_opens_only_its_own_side(client, mail, server):  # noqa: F811
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    assert await first_words(server, bearer(agent[1])) == {"error": "unauthorized"}
    assert (await client.get("/api/sync/records", headers=bearer(agent[1]))).status_code == 401
    for path in ("agent", "streams/x"):
        with pytest.raises(InvalidStatus) as refused:
            await open_socket(server, path, auth)
        response = refused.value.response
        assert (response.status_code, json.loads(response.body)) == (401, {"error": "unauthorized"})


async def test_an_agent_cannot_take_the_connection_of_another(client, mail, server):  # noqa: F811
    auth = await signed_up(client, mail)
    agent, other = await add_agent(client, auth), await add_agent(client, auth, "Home")
    async with open_socket(server, "agent", agent_auth(agent)) as line:
        async with open_socket(server, "connect", auth) as socket:
            await socket.send(json.dumps({"agent_id": agent[0], "host": "10.0.0.5", "port": 22}))
            request = await next_message(line)
            assert (request["host"], request["port"]) == ("10.0.0.5", 22)
            path = f"streams/{request['stream']}"
            with pytest.raises(InvalidStatus) as refused:
                await open_socket(server, path, agent_auth(other))
            assert refused.value.response.status_code == 404
            async with open_socket(server, "agent", agent_auth(other)) as other_line:
                await other_line.send(json.dumps({"stream": request["stream"], "error": "relay_address_unreachable"}))
                async with open_socket(server, path, agent_auth(agent)) as stream:
                    assert await next_message(socket) == {"status": "connected"}
                    with pytest.raises(InvalidStatus):
                        await open_socket(server, path, agent_auth(agent))
                    await socket.send(b"SSH")
                    assert await stream.recv() == b"SSH"


async def test_the_newest_connection_of_an_agent_is_used_and_the_other_takes_over(client, mail, server):  # noqa: F811
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)

    async def asked(line, other):
        async with open_socket(server, "connect", auth) as socket:
            await socket.send(json.dumps({"agent_id": agent[0], "host": "10.0.0.5", "port": 22}))
            request = await next_message(line)
            await line.send(json.dumps({"stream": request["stream"], "error": "relay_address_unreachable"}))
            assert await next_message(socket) == {"error": "relay_address_unreachable"}

    async with open_socket(server, "agent", agent_auth(agent)) as older:
        async with open_socket(server, "agent", agent_auth(agent)) as newer:
            await asked(newer, older)
        await until(lambda: len(hub._lines[agent[0]]) == 1)
        await asked(older, newer)


async def revoke(client, panel, csrf, auth, agent_id):  # noqa: F811
    [device] = (await client.get("/api/account", headers=auth)).json()["devices"]
    return await client.post(f"/api/devices/{device['id']}/revoke", headers=auth)


async def disable(client, panel, csrf, auth, agent_id):  # noqa: F811
    return await panel.post(f"/api/admin/users/{await stored('user@example.test', 'id')}/disable", headers=csrf)


async def erase(client, panel, csrf, auth, agent_id):  # noqa: F811
    return await panel.delete(f"/api/admin/users/{await stored('user@example.test', 'id')}", headers=csrf)


async def remove(client, panel, csrf, auth, agent_id):  # noqa: F811
    return await client.delete(f"/api/relay/agents/{agent_id}", headers=auth)


async def administrator_removes(client, panel, csrf, auth, agent_id):  # noqa: F811
    return await panel.delete(f"/api/admin/relay-agents/{agent_id}", headers=csrf)


async def turn_off(client, panel, csrf, auth, agent_id):  # noqa: F811
    return await panel.put("/api/admin/settings", json={"values": {"relay_agents": "off"}}, headers=csrf)


@pytest.mark.parametrize(
    ("end_the_right", "code", "agent_stays"),
    [
        (revoke, "unauthorized", True),
        (disable, "account_disabled", False),
        (erase, "unauthorized", False),
        (remove, "relay_agent_not_found", False),
        (administrator_removes, "relay_agent_not_found", False),
        (turn_off, "relay_disabled", False),
    ],
)
async def test_an_open_connection_ends_with_the_right_to_it(
    client,
    mail,  # noqa: F811
    panel,  # noqa: F811
    server,
    machine,
    monkeypatch,
    end_the_right,
    code,
    agent_stays,
):
    csrf, _ = await set_up(panel, monkeypatch)
    auth = await signed_up(client, mail)
    bystander = await signed_up(client, mail, "bystander@example.test")
    agent, other = await add_agent(client, auth), await add_agent(client, bystander)
    async with agent_running(server, other, machine.port) as other_id:
        async with open_socket(server, "agent", agent_auth(agent)) as line:
            async with (
                open_socket(server, "connect", auth) as socket,
                passage(server, bystander, other_id, machine.port) as others,
            ):
                await socket.send(json.dumps({"agent_id": agent[0], "host": "10.0.0.5", "port": 22}))
                request = await next_message(line)
                async with open_socket(server, f"streams/{request['stream']}", agent_auth(agent)) as stream:
                    assert await next_message(socket) == {"status": "connected"}
                    await hub.recheck()
                    await socket.send(b"still open")
                    assert await stream.recv() == b"still open"

                    assert (await end_the_right(client, panel, csrf, auth, agent[0])).status_code == 204
                    await hub.recheck()
                    assert await next_message(socket) == {"error": code}
                    await ended(socket)
                    await ended(stream)
                    if end_the_right is not turn_off:
                        assert await echoes(others), "the connections of others stay"
                    if agent_stays:
                        assert hub.is_online(agent[0])
                    else:
                        await ended(line)
        assert await refusal_or_first_words(server, auth, agent[0], machine.port) == {"error": code}


async def test_a_right_that_ends_while_the_agent_connects_opens_nothing(client, mail, server):  # noqa: F811
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    [device] = (await client.get("/api/account", headers=auth)).json()["devices"]
    logged = len(await activity("relay_connected"))
    async with open_socket(server, "agent", agent_auth(agent)) as line:
        async with open_socket(server, "connect", auth) as socket:
            await socket.send(json.dumps({"agent_id": agent[0], "host": "10.0.0.5", "port": 22}))
            request = await next_message(line)
            assert (await client.post(f"/api/devices/{device['id']}/revoke", headers=auth)).status_code == 204
            async with open_socket(server, f"streams/{request['stream']}", agent_auth(agent)) as stream:
                assert await next_message(socket) == {"error": "unauthorized"}
                await ended(socket)
                await ended(stream)
    assert len(await activity("relay_connected")) == logged


async def refusal_or_first_words(server, auth, agent_id, port):
    async with open_socket(server, "connect", auth) as socket:
        try:
            return await answer_to(socket, agent_id, port)
        except ConnectionClosed:
            raise AssertionError("the socket closed without a code") from None


async def test_a_password_change_ends_the_connections_of_the_other_devices(client, mail, server, machine):  # noqa: F811
    keys = Keys("user@example.test")
    first = await register(client, keys)
    await verify(client, mail, keys)
    _, second = await collected(client, keys, first)
    async with agent_running(server, await add_agent(client, bearer(first)), machine.port) as agent_id:
        async with (
            passage(server, bearer(first), agent_id, machine.port) as kept,
            passage(server, bearer(second), agent_id, machine.port) as cut,
        ):
            body = {"auth_key": keys.auth_key, "new": {"kdf": kdf(), "auth_key": b64(32), "wrap_pw": sealed()}}
            res = await client.post("/api/account/password", json=body, headers=bearer(first))
            assert res.status_code == 204
            await hub.recheck()
            assert await next_message(cut) == {"error": "unauthorized"}
            assert await echoes(kept)


async def test_a_check_that_fails_by_itself_ends_nothing(client, mail, server, machine, monkeypatch):  # noqa: F811
    auth = await signed_up(client, mail)
    async with agent_running(server, await add_agent(client, auth), machine.port) as agent_id:
        async with passage(server, auth, agent_id, machine.port) as socket:

            def away():
                raise OSError("the database is away")

            with monkeypatch.context() as patched:
                patched.setattr(relay, "async_session", away)
                await hub.recheck()
            assert await echoes(socket) and hub.is_online(agent_id)


async def test_the_operator_turns_relay_agents_off(client, mail, panel, server, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    assert (await client.get("/api/account", headers=auth)).json()["relay_agents_available"] is True
    assert (await turn_off(client, panel, csrf, auth, agent[0])).status_code == 204
    assert (await client.get("/api/account", headers=auth)).json()["relay_agents_available"] is False
    assert await first_words(server, auth) == {"error": "relay_disabled"}
    with pytest.raises(InvalidStatus) as refused:
        await open_socket(server, "agent", agent_auth(agent))
    assert json.loads(refused.value.response.body) == {"error": "relay_disabled"}
    res = await client.post("/api/relay/agents", json={"name": "Home"}, headers=auth)
    assert (res.status_code, res.json()) == (403, {"error": "relay_disabled"})
    assert len((await client.get("/api/relay/agents", headers=auth)).json()) == 1
    assert (await client.delete(f"/api/relay/agents/{agent[0]}", headers=auth)).status_code == 204


async def test_an_administrator_sees_and_removes_an_agent(client, mail, panel, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    auth = await signed_up(client, mail)
    agent_id, token = await add_agent(client, auth)
    path = f"/api/admin/users/{await stored('user@example.test', 'id')}"
    page = await panel.get(path)
    [shown] = page.json()["relay_agents"]
    assert (shown["id"], shown["name"], shown["online"]) == (agent_id, "Office", False)
    assert token not in page.text
    assert (await panel.delete(f"/api/admin/relay-agents/{agent_id}")).status_code == 403
    assert (await panel.delete(f"/api/admin/relay-agents/{agent_id}", headers=csrf)).status_code == 204
    assert (await panel.get(path)).json()["relay_agents"] == []
    assert (await activity("relay_agent_removed"))[-1][1:3] == ("operator", "admin")
    assert (await panel.delete(f"/api/admin/relay-agents/{agent_id}", headers=csrf)).status_code == 404


async def test_open_waiting_and_control_connections_share_one_limit(client, mail, server, machine, monkeypatch):  # noqa: F811
    monkeypatch.setattr(relay, "CONNECTIONS_PER_ACCOUNT", 3)
    auth = await signed_up(client, mail)
    other = await signed_up(client, mail, "other@example.test")
    agent, others = await add_agent(client, auth), await add_agent(client, other)
    account = await stored("user@example.test", "id")
    async with (
        agent_running(server, agent, machine.port) as agent_id,
        agent_running(server, others, machine.port) as other_id,
        passage(server, auth, agent_id, machine.port),
    ):
        async with open_socket(server, "connect", auth):
            await until(lambda: hub._places[account] == 3)
            assert await first_words(server, auth) == {"error": "relay_too_many_connections"}
            with pytest.raises(InvalidStatus) as refused:
                await open_socket(server, "agent", agent_auth(agent))
            assert refused.value.response.status_code == 429
            async with passage(server, other, other_id, machine.port) as socket:
                assert await echoes(socket)
        await until(lambda: hub._places[account] == 2)
        async with passage(server, auth, agent_id, machine.port) as socket:
            assert await echoes(socket)
    await until(lambda: not hub._places)


async def test_new_connections_are_limited_over_time(client, mail, server, machine, monkeypatch):  # noqa: F811
    monkeypatch.setattr(relay_routes, "ATTEMPTS_PER_ACCOUNT", 2)
    auth = await signed_up(client, mail)
    async with listening(machine.echo) as closed:
        pass
    agent = await add_agent(client, auth)
    async with agent_running(server, agent, machine.port, closed) as agent_id:
        for _ in range(4):
            assert await refusal(server, auth, agent_id, closed) == {"error": "relay_address_unreachable"}
        async with passage(server, auth, agent_id, machine.port):
            pass
        assert await refusal(server, auth, agent_id, 1) == {"error": "relay_address_not_allowed"}
        assert await refusal(server, auth, agent_id, machine.port) == {"error": "rate_limited"}
    assert machine.connections == 1


async def test_a_silent_agent_and_a_silent_app_time_out(client, mail, server, machine, monkeypatch):  # noqa: F811
    monkeypatch.setattr(relay, "OPEN_SECONDS", 0.2)
    monkeypatch.setattr(relay_routes, "TARGET_SECONDS", 0.2)
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    assert await first_words(server, auth) == {"error": "invalid_request"}
    async with open_socket(server, "agent", agent_auth(agent)) as line:
        assert await refusal(server, auth, agent[0], 22) == {"error": "relay_agent_offline"}
        request = await next_message(line)
        with pytest.raises(InvalidStatus) as refused:
            await open_socket(server, f"streams/{request['stream']}", agent_auth(agent))
        assert refused.value.response.status_code == 404
    await until(lambda: not hub.is_online(agent[0]))
    monkeypatch.setattr(relay_routes, "LINE_SILENCE_SECONDS", 0.2)
    async with open_socket(server, "agent", agent_auth(agent)) as line:
        await ended(line)
    await until(lambda: not hub._places)


async def test_an_app_that_reads_nothing_stops_the_machine_and_nobody_else(client, mail, server, machine):  # noqa: F811
    total = 200 * 1024 * 1024
    piece = secrets.token_bytes(1024 * 1024)
    sent = 0

    async def flood(reader, writer):
        nonlocal sent
        while sent < total:
            writer.write(piece)
            await writer.drain()
            sent += len(piece)
        writer.close()

    auth = await signed_up(client, mail)
    other = await signed_up(client, mail, "other@example.test")
    async with listening(flood) as flooding:
        async with (
            agent_running(server, await add_agent(client, auth), flooding) as agent_id,
            agent_running(server, await add_agent(client, other), machine.port) as other_id,
            passage(server, auth, agent_id, flooding, max_queue=1) as slow,
        ):
            async with passage(server, other, other_id, machine.port) as quick:
                for _ in range(200):
                    assert await echoes(quick, secrets.token_bytes(20_000))
            assert (await client.get("/api/account", headers=other)).status_code == 200
            standing = -1
            while standing != sent:
                standing = sent
                await asyncio.sleep(1)
            assert sent < total / 4, "the machine waits, so only the buffers on the way fill"
            received, digest = 0, hashlib.sha256()
            async for data in slow:
                received += len(data)
                digest.update(data)
            assert received == total
            assert digest.digest() == hashlib.sha256(piece * (total // len(piece))).digest()


async def test_open_connections_hold_no_database_connection(client, mail, server, machine):  # noqa: F811
    auth = await signed_up(client, mail)
    async with agent_running(server, await add_agent(client, auth), machine.port) as agent_id:
        async with asyncio.TaskGroup() as group:
            done = asyncio.Event()
            ready = [asyncio.Event() for _ in range(40)]

            async def hold(opened):
                async with passage(server, auth, agent_id, machine.port) as socket:
                    opened.set()
                    await done.wait()
                    assert await echoes(socket)

            for opened in ready:
                group.create_task(hold(opened))
            for opened in ready:
                await opened.wait()
            res = await client.post("/api/account/prelogin", json={"email": "user@example.test"}, headers=H)
            assert res.status_code == 200
            assert (await client.get("/api/account", headers=auth)).status_code == 200
            done.set()
