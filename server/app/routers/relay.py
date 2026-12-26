import asyncio
import logging
from contextlib import suppress
from datetime import datetime
from typing import Annotated, Literal

from asyncpg import PostgresError
from fastapi import APIRouter, Depends, Request, Response, WebSocket, WebSocketDisconnect
from pydantic import BaseModel, Field, StringConstraints, ValidationError
from sqlalchemy import func, select
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.ext.asyncio import AsyncSession

from app import accounts, audit, clock
from app.db import async_session, get_db
from app.models import RelayAgent
from app.protocol import (
    PROTOCOL_HEADER,
    PROTOCOL_VERSION,
    ApiError,
    ErrorBody,
    ErrorCode,
    require_protocol,
)
from app.relay import copy, hub, leave, refuse_when_off
from app.routers.account import (
    Caller,
    account_in_service,
    current_device,
    locked_account,
    mail_account,
    presented_hash,
    refuse_unverified,
    signed_in_errors,
    syncing_caller,
)

logger = logging.getLogger("tildeck.relay")

router = APIRouter(prefix="/api/relay", tags=["relay"], dependencies=[Depends(require_protocol)])
sockets = APIRouter(prefix="/api/relay")

AGENTS_PER_ACCOUNT = 10
ATTEMPTS_PER_ACCOUNT = 300
TARGET_SECONDS = 15
LINE_SILENCE_SECONDS = 60

limiter = accounts.RateLimiter()

ACCOUNT_CANNOT_USE_AGENTS = (
    403,
    "The email address is not confirmed, the account is disabled, is being deleted, or has to turn two-factor sign-in"
    " on first, or this server does not allow relay agents",
)


class RelayAgentView(BaseModel):
    id: str
    name: str
    created_at: datetime
    last_seen_at: datetime | None
    online: bool = Field(description="The agent is connected to this server now")


class NewRelayAgent(BaseModel):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]


class AddedRelayAgent(BaseModel):
    agent: RelayAgentView
    token: str = Field(description="Shown this once; the server keeps only a hash of it")


class Target(BaseModel):
    agent_id: str = Field(max_length=36)
    host: str = Field(pattern=r"^[A-Za-z0-9._:%-]{1,253}$")
    port: int = Field(ge=1, le=65535)

    def __str__(self) -> str:
        return f"[{self.host}]:{self.port}" if ":" in self.host else f"{self.host}:{self.port}"


class AgentRefusal(BaseModel):
    stream: str
    error: Literal[ErrorCode.relay_address_not_allowed, ErrorCode.relay_address_unreachable]


async def agents_of(session: AsyncSession, account_id: str) -> list[RelayAgentView]:
    rows = await session.scalars(
        select(RelayAgent).where(RelayAgent.account_id == account_id).order_by(RelayAgent.created_at)
    )
    return [_view(row) for row in rows]


def _view(agent: RelayAgent) -> RelayAgentView:
    return RelayAgentView(
        id=agent.id,
        name=agent.name,
        created_at=agent.created_at,
        last_seen_at=agent.last_seen_at,
        online=hub.is_online(agent.id),
    )


async def _own_agent(session: AsyncSession, account_id: str, agent_id: str) -> RelayAgent:
    agent = await session.get(RelayAgent, agent_id)
    if agent is None or agent.account_id != account_id:
        raise ApiError(404, ErrorCode.relay_agent_not_found)
    return agent


async def remove_agent(session: AsyncSession, agent: RelayAgent, *, actor: str, source: str) -> None:
    audit.record(
        session,
        actor=actor,
        source=source,
        action="relay_agent_removed",
        entity="relay_agent",
        entity_id=agent.id,
        old_value=agent.name,
    )
    await session.delete(agent)
    await session.commit()


@router.get(
    "/agents",
    response_model=list[RelayAgentView],
    operation_id="listRelayAgents",
    responses=signed_in_errors(),
)
async def list_agents(
    caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> list[RelayAgentView]:
    return await agents_of(session, caller.account.id)


@router.post(
    "/agents",
    response_model=AddedRelayAgent,
    status_code=201,
    operation_id="addRelayAgent",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_AGENTS, (409, "The account has the most agents it can have")),
)
async def add_agent(
    body: NewRelayAgent,
    request: Request,
    caller: Caller = Depends(current_device),
    session: AsyncSession = Depends(get_db),
) -> AddedRelayAgent:
    refuse_unverified(caller)
    await refuse_when_off(session)
    account = await locked_account(session, caller)
    count = await session.scalar(
        select(func.count()).select_from(RelayAgent).where(RelayAgent.account_id == account.id)
    )
    if count >= AGENTS_PER_ACCOUNT:
        raise ApiError(409, ErrorCode.relay_too_many_agents)
    token, token_hash = accounts.new_token()
    agent = RelayAgent(
        id=accounts.new_id(),
        account_id=account.id,
        name=body.name,
        token_hash=token_hash,
        created_at=clock.now(),
    )
    session.add(agent)
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="relay_agent_added",
        entity="relay_agent",
        entity_id=agent.id,
        new_value=agent.name,
    )
    await session.commit()
    await mail_account(request, session, account, "relay_agent_added", agent=agent.name, device=caller.device.name)
    return AddedRelayAgent(agent=_view(agent), token=token)


@router.delete(
    "/agents/{agent_id}",
    status_code=204,
    operation_id="removeRelayAgent",
    responses=signed_in_errors((404, "No such agent")),
)
async def remove_own_agent(
    agent_id: str, caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> Response:
    account = await locked_account(session, caller)
    agent = await _own_agent(session, account.id, agent_id)
    await remove_agent(session, agent, actor=account.email, source="user")
    return Response(status_code=204)


@sockets.websocket("/connect")
async def connect(socket: WebSocket) -> None:
    await socket.accept()
    try:
        error = await _connect(socket)
    except ApiError as refusal:
        error = refusal.body
    except WebSocketDisconnect:
        return
    except SQLAlchemyError, PostgresError, OSError:
        logger.exception("A relay connection was refused, because the database did not answer")
        error = ErrorBody(error=ErrorCode.database_unavailable)
    await leave(socket, error)


async def _connect(socket: WebSocket) -> ErrorBody | None:
    if socket.headers.get(PROTOCOL_HEADER) != str(PROTOCOL_VERSION):
        raise ApiError(400, ErrorCode.unsupported_protocol)
    authorization = socket.headers.get("authorization")
    async with async_session() as session:
        caller = await syncing_caller(session, authorization)
        await refuse_when_off(session)
    with hub.place(caller.account.id):
        target = await _target(socket)
        async with async_session() as session:
            agent = await _own_agent(session, caller.account.id, target.agent_id)
        return await _pass_through(socket, authorization, caller, agent, target)


async def _target(socket: WebSocket) -> Target:
    try:
        async with asyncio.timeout(TARGET_SECONDS):
            message = await socket.receive()
        if message["type"] == "websocket.disconnect":
            raise WebSocketDisconnect(message["code"])
        return Target.model_validate_json(message.get("text") or "")
    except TimeoutError, ValidationError:
        raise ApiError(422, ErrorCode.invalid_request) from None


async def _pass_through(
    socket: WebSocket, authorization: str | None, caller: Caller, agent: RelayAgent, target: Target
) -> ErrorBody | None:
    async def note(session: AsyncSession, action: str) -> None:
        audit.record(
            session,
            actor=caller.account.email,
            source="user",
            action=action,
            entity="relay_agent",
            entity_id=agent.id,
            new_value=f"{caller.device.name} > {agent.name} > {target}",
        )
        await session.commit()

    async def still_allowed(session: AsyncSession) -> None:
        now = await syncing_caller(session, authorization)
        await refuse_when_off(session)
        await _own_agent(session, now.account.id, agent.id)

    if not limiter.take(caller.account.id, ATTEMPTS_PER_ACCOUNT):
        raise ApiError(429, ErrorCode.rate_limited)
    try:
        async with hub.stream(agent.id, target.host, target.port) as machine:
            async with async_session() as session:
                await still_allowed(session)
                await note(session, "relay_connected")
            await socket.send_text('{"status":"connected"}')
            return await hub.run((authorization, agent.id), still_allowed, copy(socket, machine), copy(machine, socket))
    except ApiError as refusal:
        if refusal.body.error is ErrorCode.relay_address_not_allowed:
            async with async_session() as session:
                await note(session, "relay_refused")
        else:
            limiter.give_back(caller.account.id)
        raise


async def _serving_agent(session: AsyncSession, authorization: str | None) -> RelayAgent:
    agent = await session.scalar(select(RelayAgent).where(RelayAgent.token_hash == presented_hash(authorization)))
    if agent is None:
        raise ApiError(401, ErrorCode.unauthorized)
    await account_in_service(session, agent.account_id)
    await refuse_when_off(session)
    agent.last_seen_at = clock.now()
    await session.commit()
    return agent


@sockets.websocket("/agent")
async def agent_line(socket: WebSocket) -> None:
    authorization = socket.headers.get("authorization")
    async with async_session() as session:
        agent = await _serving_agent(session, authorization)
    with hub.place(agent.account_id):
        await socket.accept()
        with hub.line(agent.id, socket):
            await hub.run(
                (authorization,),
                lambda session: _serving_agent(session, authorization),
                _listen(agent.id, socket),
            )
    await leave(socket)


async def _listen(agent_id: str, socket: WebSocket) -> None:
    with suppress(TimeoutError):
        while True:
            async with asyncio.timeout(LINE_SILENCE_SECONDS):
                message = await socket.receive()
            if message["type"] == "websocket.disconnect":
                return
            with suppress(ValidationError):
                refusal = AgentRefusal.model_validate_json(message.get("text") or "")
                hub.refuse(agent_id, refusal.stream, refusal.error)


@sockets.websocket("/streams/{stream_id}")
async def agent_stream(socket: WebSocket, stream_id: str) -> None:
    async with async_session() as session:
        agent = await _serving_agent(session, socket.headers.get("authorization"))
    waiting = hub.claim(agent.id, stream_id)
    await socket.accept()
    await waiting.hand_over(socket)
    await leave(socket)
