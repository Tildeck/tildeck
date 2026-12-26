import asyncio
import json
import logging
from collections import Counter, defaultdict
from collections.abc import AsyncIterator, Awaitable, Callable, Coroutine, Iterator
from contextlib import asynccontextmanager, contextmanager, suppress
from dataclasses import dataclass, field

from sqlalchemy.ext.asyncio import AsyncSession
from starlette.websockets import WebSocket, WebSocketDisconnect

from app import accounts, settings_store
from app.db import async_session
from app.protocol import ApiError, ErrorBody, ErrorCode

logger = logging.getLogger("tildeck.relay")

CONNECTIONS_PER_ACCOUNT = 100
OPEN_SECONDS = 15
CLOSE_SECONDS = 5
RECHECK_SECONDS = 15

type Check = Callable[[AsyncSession], Awaitable[object]]


async def is_on(session: AsyncSession) -> bool:
    return await settings_store.get_value(session, "relay_agents") == "on"


async def refuse_when_off(session: AsyncSession) -> None:
    if not await is_on(session):
        raise ApiError(403, ErrorCode.relay_disabled)


def _future() -> asyncio.Future:
    return asyncio.get_running_loop().create_future()


@dataclass(eq=False)
class Waiting:
    agent_id: str
    answer: asyncio.Future[WebSocket] = field(default_factory=_future)
    finished: asyncio.Event = field(default_factory=asyncio.Event)

    async def hand_over(self, socket: WebSocket) -> None:
        if not self.answer.done():
            self.answer.set_result(socket)
        await self.finished.wait()

    def refuse(self, code: ErrorCode) -> None:
        if not self.answer.done():
            self.answer.set_exception(ApiError(502, code))


@dataclass(eq=False)
class Link:
    key: tuple[str | None, ...]
    check: Check
    cut: asyncio.Future[ErrorBody] = field(default_factory=_future)


class Hub:
    def __init__(self) -> None:
        self._places: Counter[str] = Counter()
        self._lines: dict[str, list[WebSocket]] = defaultdict(list)
        self._waiting: dict[str, Waiting] = {}
        self._links: set[Link] = set()

    def is_online(self, agent_id: str) -> bool:
        return bool(self._lines.get(agent_id))

    @contextmanager
    def place(self, account_id: str) -> Iterator[None]:
        if self._places[account_id] >= CONNECTIONS_PER_ACCOUNT:
            raise ApiError(429, ErrorCode.relay_too_many_connections)
        self._places[account_id] += 1
        try:
            yield
        finally:
            self._places[account_id] -= 1
            if not self._places[account_id]:
                del self._places[account_id]

    @contextmanager
    def line(self, agent_id: str, socket: WebSocket) -> Iterator[None]:
        self._lines[agent_id].append(socket)
        try:
            yield
        finally:
            self._lines[agent_id].remove(socket)
            if not self._lines[agent_id]:
                del self._lines[agent_id]

    @asynccontextmanager
    async def stream(self, agent_id: str, host: str, port: int) -> AsyncIterator[WebSocket]:
        if not self.is_online(agent_id):
            raise ApiError(503, ErrorCode.relay_agent_offline)
        newest_line = self._lines[agent_id][-1]
        stream_id, waiting = accounts.new_id(), Waiting(agent_id)
        self._waiting[stream_id] = waiting
        try:
            try:
                async with asyncio.timeout(OPEN_SECONDS):
                    await newest_line.send_text(json.dumps({"stream": stream_id, "host": host, "port": port}))
                    machine = await waiting.answer
            except TimeoutError, WebSocketDisconnect, RuntimeError:
                raise ApiError(503, ErrorCode.relay_agent_offline) from None
            yield machine
        finally:
            self._waiting.pop(stream_id, None)
            waiting.finished.set()

    def claim(self, agent_id: str, stream_id: str) -> Waiting:
        waiting = self._waiting.get(stream_id)
        if waiting is None or waiting.agent_id != agent_id:
            raise ApiError(404, ErrorCode.not_found)
        return self._waiting.pop(stream_id)

    def refuse(self, agent_id: str, stream_id: str, code: ErrorCode) -> None:
        waiting = self._waiting.get(stream_id)
        if waiting is not None and waiting.agent_id == agent_id:
            waiting.refuse(code)

    async def run(self, key: tuple[str | None, ...], check: Check, *work: Coroutine) -> ErrorBody | None:
        link = Link(key, check)
        tasks = [asyncio.create_task(w) for w in work]
        self._links.add(link)
        try:
            await asyncio.wait([link.cut, *tasks], return_when=asyncio.FIRST_COMPLETED)
            return link.cut.result() if link.cut.done() else None
        finally:
            self._links.discard(link)
            for task in tasks:
                task.cancel()
            for ended in await asyncio.gather(*tasks, return_exceptions=True):
                if isinstance(ended, Exception) and not isinstance(ended, (WebSocketDisconnect, RuntimeError)):
                    logger.error("A relay connection failed", exc_info=ended)

    async def recheck(self) -> None:
        refusals: dict[tuple[str | None, ...], ErrorBody | None] = {}
        for link in list(self._links):
            if link.key not in refusals:
                refusals[link.key] = await _refusal(link.check)
            refusal = refusals[link.key]
            if refusal is not None and not link.cut.done():
                link.cut.set_result(refusal)

    async def keep_rechecking(self) -> None:
        while True:
            await asyncio.sleep(RECHECK_SECONDS)
            await self.recheck()


async def _refusal(check: Check) -> ErrorBody | None:
    try:
        async with async_session() as session:
            await check(session)
    except ApiError as refusal:
        return refusal.body
    except Exception as failure:  # noqa: BLE001
        logger.warning("Could not check a relay connection, so it stays open: %s", type(failure).__name__)
    return None


async def copy(source: WebSocket, target: WebSocket) -> None:
    while True:
        message = await source.receive()
        data = message.get("bytes")
        if data is None:
            return
        await target.send_bytes(data)


async def leave(socket: WebSocket, error: ErrorBody | None = None) -> None:
    with suppress(WebSocketDisconnect, RuntimeError, TimeoutError):
        async with asyncio.timeout(CLOSE_SECONDS):
            if error is not None:
                await socket.send_text(error.model_dump_json(exclude_none=True))
            await socket.close()


hub = Hub()
