import asyncio
import ipaddress
import json
import logging
import os
import re
import signal
import sys
import time
from collections.abc import Coroutine, Mapping
from contextlib import suppress
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlsplit
from uuid import UUID

from websockets.asyncio.client import ClientConnection, connect
from websockets.client import backoff
from websockets.exceptions import ConnectionClosed, InvalidStatus, SecurityError

logger = logging.getLogger("tildeck.agent")

CONNECTED = Path("/tmp/connected")
HEARTBEAT_SECONDS = 20
LINE_PING_TIMEOUT = 20
STREAM_PING_TIMEOUT = 600
DIAL_SECONDS = 10
LONGEST_DELAY = 30
STEADY_SECONDS = 60
PIECE = 32 * 1024
LARGEST_MESSAGE = 64 * 1024
MOST_REQUESTS = 100

ADDRESS = re.compile(r"(?:\[(?P<v6>[0-9A-Fa-f:.]+)\]|(?P<name>[A-Za-z0-9._-]+)):(?P<port>[0-9]{1,5})")
TOKEN = re.compile(r"[A-Za-z0-9_-]{32,}")

type Address = tuple[str, int]


class ConfigurationError(Exception):
    pass


@dataclass(frozen=True)
class Configuration:
    server: str
    token: str = field(repr=False)
    allowed: frozenset[Address]

    @classmethod
    def read(cls, environment: Mapping[str, str]) -> "Configuration":
        return cls(
            server=_server(environment.get("TILDECK_SERVER", "").strip()),
            token=_token(environment.get("TILDECK_AGENT_TOKEN", "").strip()),
            allowed=_allowed(environment.get("TILDECK_ALLOW", "")),
        )


def _server(value: str) -> str:
    problem = ConfigurationError(
        "TILDECK_SERVER must be the https address of your Tildeck server, such as https://sync.example.com."
    )
    try:
        address = urlsplit(value)
        address.port
    except ValueError:
        raise problem from None
    if not address.hostname or address.username or address.path not in ("", "/") or address.query or address.fragment:
        raise problem
    if address.scheme == "https":
        return f"wss://{address.netloc}"
    if address.scheme == "http" and _is_loopback(address.hostname):
        return f"ws://{address.netloc}"
    raise problem


def _is_loopback(host: str) -> bool:
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return host == "localhost"


def _token(value: str) -> str:
    if not value or value == "change-me":
        raise ConfigurationError("TILDECK_AGENT_TOKEN is missing. Tildeck shows it when you add a relay agent.")
    if not TOKEN.fullmatch(value):
        raise ConfigurationError("TILDECK_AGENT_TOKEN is not a relay agent's token. Copy the whole token again.")
    return value


def _allowed(value: str) -> frozenset[Address]:
    entries = [entry.strip() for entry in value.split(",") if entry.strip()]
    if not entries:
        raise ConfigurationError(
            "TILDECK_ALLOW is missing. List the addresses this agent may reach, such as 192.168.1.10:22."
        )
    return frozenset(_address(entry) for entry in entries)


def _address(entry: str) -> Address:
    problem = ConfigurationError(f"TILDECK_ALLOW has an entry that is not one address and one port: {entry}")
    match = ADDRESS.fullmatch(entry)
    if match is None or not 1 <= int(match["port"]) <= 65535:
        raise problem
    host = (match["v6"] or match["name"]).lower()
    try:
        if match["v6"]:
            ipaddress.IPv6Address(host)
        elif not re.search("[a-z]", host):
            ipaddress.IPv4Address(host)
    except ValueError:
        raise problem from None
    return host, int(match["port"])


class Agent:
    def __init__(self, configuration: Configuration) -> None:
        self._configuration = configuration
        self._serving: set[asyncio.Task] = set()

    async def run(self) -> None:
        delays = backoff(max_delay=LONGEST_DELAY)
        while True:
            started = time.monotonic()
            try:
                await self._hold_line()
                logger.warning("The server closed the connection.")
            except Exception as failure:  # noqa: BLE001
                logger.warning("%s", _in_one_line(explain(failure)))
            if time.monotonic() - started > STEADY_SECONDS:
                delays = backoff(max_delay=LONGEST_DELAY)
            await asyncio.sleep(next(delays))

    def _open(self, path: str, ping_timeout: float) -> connect:
        return connect(
            f"{self._configuration.server}/api/relay/{path}",
            additional_headers={"Authorization": f"Bearer {self._configuration.token}"},
            compression=None,
            ping_timeout=ping_timeout,
            max_size=LARGEST_MESSAGE,
            max_queue=4,
        )

    async def _hold_line(self) -> None:
        async with self._open("agent", LINE_PING_TIMEOUT) as line:
            logger.info(
                "Connected to %s. Addresses it may reach: %d.",
                self._configuration.server,
                len(self._configuration.allowed),
            )
            heartbeat = asyncio.create_task(_keep_alive(line))
            CONNECTED.touch()
            try:
                async for message in line:
                    if len(self._serving) < MOST_REQUESTS and (request := _request(message)) is not None:
                        self._start(self._serve(line, *request))
            finally:
                CONNECTED.unlink(missing_ok=True)
                heartbeat.cancel()

    def _start(self, serving: Coroutine) -> None:
        task = asyncio.create_task(serving)
        self._serving.add(task)
        task.add_done_callback(self._serving.discard)

    async def _serve(self, line: ClientConnection, stream: str, host: str, port: int) -> None:
        if (host.lower(), port) not in self._configuration.allowed:
            logger.warning("Refused %r port %r: it is not in TILDECK_ALLOW.", host, port)
            await _refuse(line, stream, "relay_address_not_allowed")
            return
        try:
            async with asyncio.timeout(DIAL_SECONDS):
                reader, writer = await asyncio.open_connection(host.lower(), port)
        except (OSError, UnicodeError) as failure:
            logger.warning("Could not reach %s port %d: %s", host, port, str(failure) or type(failure).__name__)
            await _refuse(line, stream, "relay_address_unreachable")
            return
        try:
            async with self._open(f"streams/{UUID(stream)}", STREAM_PING_TIMEOUT) as passage:
                logger.info("Opened %s port %d.", host, port)
                await _join(reader, writer, passage)
                logger.info("Closed %s port %d.", host, port)
        except Exception as failure:  # noqa: BLE001
            logger.warning("The connection to %s port %d ended: %s", host, port, _in_one_line(explain(failure)))
        finally:
            writer.close()


def _request(message: str | bytes) -> tuple[str, str, int] | None:
    try:
        asked = json.loads(message)
        stream, host, port = asked["stream"], asked["host"], asked["port"]
    except ValueError, KeyError, TypeError, RecursionError:
        return None
    return (stream, host, port) if isinstance(stream, str) and isinstance(host, str) and type(port) is int else None


async def _keep_alive(line: ClientConnection) -> None:
    with suppress(ConnectionClosed):
        while True:
            await line.send('{"status":"alive"}')
            await asyncio.sleep(HEARTBEAT_SECONDS)


async def _refuse(line: ClientConnection, stream: str, error: str) -> None:
    with suppress(ConnectionClosed):
        await line.send(json.dumps({"stream": stream, "error": error}))


async def _join(reader: asyncio.StreamReader, writer: asyncio.StreamWriter, passage: ClientConnection) -> None:
    async def from_machine() -> None:
        while data := await reader.read(PIECE):
            await passage.send(data)

    async def to_machine() -> None:
        async for data in passage:
            writer.write(data)
            await writer.drain()

    tasks = [asyncio.create_task(from_machine()), asyncio.create_task(to_machine())]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


REFUSALS = {
    "unauthorized": "The server refused this agent's token. The agent was removed, or TILDECK_AGENT_TOKEN is wrong.",
    "account_disabled": "The account of this agent is disabled.",
    "account_deletion_scheduled": "The account of this agent is being deleted.",
    "relay_disabled": "Relay agents are turned off on this server.",
    "relay_too_many_connections": "The account has too many connections through relay agents now.",
    "not_found": "The app stopped waiting for this connection.",
}


def _in_one_line(text: str) -> str:
    return text.encode("unicode_escape").decode()


def explain(failure: Exception) -> str:
    if isinstance(failure, SecurityError):
        return "The server's address redirects to another one. Put the final address in TILDECK_SERVER."
    if isinstance(failure, ConnectionClosed):
        return f"Lost the connection to the server ({failure})."
    if not isinstance(failure, InvalidStatus):
        return f"Could not connect to the server: {str(failure) or type(failure).__name__}"
    status, code = failure.response.status_code, _error_code(failure.response.body)
    if code is not None:
        return REFUSALS.get(code, f"The server refused this agent ({code}).")
    if status == 404:
        return "No answer to a WebSocket connection (404). The proxy in front of the server must pass them on."
    if status == 403:
        return "The server has no relay (403): update it. Or a proxy in front of it refused the connection."
    return f"The server, or a proxy in front of it, answered with HTTP status {status}."


def _error_code(body: bytes | None) -> str | None:
    try:
        code = json.loads(body or b"")["error"]
    except ValueError, KeyError, TypeError, RecursionError:
        return None
    return code if isinstance(code, str) else None


async def main() -> None:
    CONNECTED.unlink(missing_ok=True)
    asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, asyncio.current_task().cancel)
    with suppress(asyncio.CancelledError):
        await Agent(Configuration.read(os.environ)).run()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, stream=sys.stdout, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("websockets").setLevel(logging.WARNING)
    try:
        asyncio.run(main())
    except ConfigurationError as problem:
        sys.exit(f"Refusing to start: {problem}")
