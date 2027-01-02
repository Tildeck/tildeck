import asyncio
import logging
from collections.abc import AsyncGenerator, AsyncIterator
from datetime import datetime
from typing import Any

from fastapi import APIRouter, Depends, Request, Response
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from starlette.types import Receive, Scope, Send

from app import accounts, audit, backups, clock, destinations
from app.db import get_db
from app.destinations import DestinationFailed, DestinationOptions, Kind
from app.models import BackupDestination, BackupFile
from app.protocol import ApiError, ErrorCode, require_protocol
from app.routers.account import (
    Caller,
    current_device,
    locked_account,
    mail_account,
    prove_owner,
    refuse_unverified,
    signed_in_errors,
    syncing_caller,
)
from app.routers.account_changes import OwnerProof

logger = logging.getLogger("tildeck.backups")

router = APIRouter(prefix="/api/backup", tags=["backup"], dependencies=[Depends(require_protocol)])

DESTINATIONS_PER_ACCOUNT = 5
USUAL_KEEP = 30
MOST_KEPT = 1000
CHECK_SECONDS = 45
checks = asyncio.Semaphore(2)
downloads = asyncio.Semaphore(4)

ACCOUNT_CANNOT_BACK_UP = (
    403,
    "The email address is not confirmed, the account is disabled, is being deleted, or has to turn two-factor sign-in"
    " on first, or this server does not make backups",
)
NO_SUCH_DESTINATION = (404, "No such destination")
DESTINATION_FAILED = (502, "The destination could not be used; the code says why")


class BackupDestinationView(BaseModel):
    id: str
    kind: Kind
    place: str = Field(description="Where the backups go, without access details")
    keep: int
    created_at: datetime
    backed_up_at: datetime | None = Field(description="The last good backup")
    error: str | None = Field(description="Why the last try failed; absent after a good backup")
    cleaning_failed: bool = Field(description="Old backups could not be deleted")


class BackupOverview(BaseModel):
    enabled: bool = Field(description="This server makes backups")
    destinations: list[BackupDestinationView]


class HostKeyRequest(BaseModel):
    host: str = Field(pattern=destinations.HOST)
    port: int = Field(ge=1, le=65535)


class HostKeyView(BaseModel):
    host_key: str
    fingerprint: str


class NewBackupDestination(OwnerProof):
    options: DestinationOptions
    keep: int = Field(default=USUAL_KEEP, ge=1, le=MOST_KEPT)


class BackupDestinationChange(BaseModel):
    keep: int = Field(ge=1, le=MOST_KEPT)


class BackupFileView(BaseModel):
    id: str
    created_at: datetime
    size: int


async def backup_caller(caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)) -> Caller:
    refuse_unverified(caller)
    await backups.refuse_when_off(session)
    await session.commit()
    return caller


def _view(destination: BackupDestination, backed_up_at: datetime | None) -> BackupDestinationView:
    options = backups.options_of(destination)
    return BackupDestinationView(
        id=destination.id,
        kind=options.kind,
        place=options.place,
        keep=destination.keep,
        created_at=destination.created_at,
        backed_up_at=backed_up_at,
        error=destination.last_error,
        cleaning_failed=destination.cleaning_retry_at is not None,
    )


async def _own(session: AsyncSession, account_id: str, destination_id: str) -> BackupDestination:
    destination = await session.get(BackupDestination, destination_id)
    if destination is None or destination.account_id != account_id:
        raise ApiError(404, ErrorCode.backup_destination_not_found)
    return destination


async def _refuse_one_too_many(session: AsyncSession, account_id: str) -> None:
    count = await session.scalar(
        select(func.count()).select_from(BackupDestination).where(BackupDestination.account_id == account_id)
    )
    if count >= DESTINATIONS_PER_ACCOUNT:
        raise ApiError(409, ErrorCode.backup_too_many_destinations)


@router.get(
    "/destinations", response_model=BackupOverview, operation_id="listBackupDestinations", responses=signed_in_errors()
)
async def list_destinations(
    caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> BackupOverview:
    rows = await session.execute(
        select(BackupDestination, func.max(BackupFile.created_at))
        .outerjoin(BackupFile, BackupFile.destination_id == BackupDestination.id)
        .where(BackupDestination.account_id == caller.account.id)
        .group_by(BackupDestination.id)
        .order_by(BackupDestination.created_at)
    )
    return BackupOverview(
        enabled=await backups.is_on(session), destinations=[_view(row, backed_up_at) for row, backed_up_at in rows]
    )


@router.post(
    "/host-key",
    response_model=HostKeyView,
    operation_id="readBackupHostKey",
    summary="The key that an SFTP server shows now, for the user to compare",
    responses=signed_in_errors(ACCOUNT_CANNOT_BACK_UP, DESTINATION_FAILED),
)
async def read_host_key(body: HostKeyRequest, caller: Caller = Depends(backup_caller)) -> HostKeyView:
    try:
        async with checks:
            host_key = await destinations.read_host_key(body.host, body.port)
    except DestinationFailed as failure:
        raise ApiError(502, failure.code) from None
    return HostKeyView(host_key=host_key, fingerprint=destinations.fingerprint(host_key))


@router.post(
    "/destinations",
    response_model=BackupDestinationView,
    status_code=201,
    operation_id="addBackupDestination",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_BACK_UP,
        (409, "The account has the most destinations it can have"),
        (429, "Too many requests"),
        DESTINATION_FAILED,
    ),
)
async def add_destination(
    body: NewBackupDestination,
    request: Request,
    caller: Caller = Depends(backup_caller),
    session: AsyncSession = Depends(get_db),
) -> BackupDestinationView:
    await _refuse_one_too_many(session, caller.account.id)
    await prove_owner(session, request, caller, body.auth_key, body.totp_code)
    await session.commit()
    try:
        async with checks:
            await destinations.check(body.options, seconds=CHECK_SECONDS)
    except DestinationFailed as failure:
        raise ApiError(502, failure.code) from None
    session.expire_all()
    caller = await syncing_caller(session, request.headers.get("authorization"))
    await backups.refuse_when_off(session)
    account = await locked_account(session, caller)
    await _refuse_one_too_many(session, account.id)
    destination = BackupDestination(
        id=accounts.new_id(),
        account_id=account.id,
        options_encrypted=backups.sealed(body.options),
        keep=body.keep,
        created_at=clock.now(),
    )
    session.add(destination)
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="backup_destination_added",
        entity="backup_destination",
        entity_id=destination.id,
        new_value=body.options.place,
    )
    await session.commit()
    backups.changed.set()
    await mail_account(
        request, session, account, "backup_destination_added", place=body.options.place, device=caller.device.name
    )
    return _view(destination, None)


@router.patch(
    "/destinations/{destination_id}",
    status_code=204,
    operation_id="changeBackupDestination",
    responses=signed_in_errors(ACCOUNT_CANNOT_BACK_UP, NO_SUCH_DESTINATION),
)
async def change_destination(
    destination_id: str,
    body: BackupDestinationChange,
    caller: Caller = Depends(backup_caller),
    session: AsyncSession = Depends(get_db),
) -> Response:
    account = await locked_account(session, caller)
    destination = await _own(session, account.id, destination_id)
    destination.keep = body.keep
    await session.commit()
    backups.changed.set()
    return Response(status_code=204)


@router.delete(
    "/destinations/{destination_id}",
    status_code=204,
    operation_id="removeBackupDestination",
    summary="Stop backing up to a destination; the files there stay",
    responses=signed_in_errors(NO_SUCH_DESTINATION),
)
async def remove_destination(
    destination_id: str, caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> Response:
    account = await locked_account(session, caller)
    destination = await _own(session, account.id, destination_id)
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="backup_destination_removed",
        entity="backup_destination",
        entity_id=destination.id,
        old_value=backups.options_of(destination).place,
    )
    await session.delete(destination)
    await session.commit()
    return Response(status_code=204)


@router.get(
    "/destinations/{destination_id}/files",
    response_model=list[BackupFileView],
    operation_id="listBackupFiles",
    responses=signed_in_errors(ACCOUNT_CANNOT_BACK_UP, NO_SUCH_DESTINATION),
)
async def list_files(
    destination_id: str, caller: Caller = Depends(backup_caller), session: AsyncSession = Depends(get_db)
) -> list[BackupFileView]:
    await _own(session, caller.account.id, destination_id)
    files = await session.scalars(
        select(BackupFile).where(BackupFile.destination_id == destination_id).order_by(BackupFile.created_at.desc())
    )
    return [BackupFileView(id=file.id, created_at=file.created_at, size=file.size) for file in files]


@router.get(
    "/destinations/{destination_id}/files/{file_id}",
    operation_id="downloadBackupFile",
    response_class=StreamingResponse,
    responses=signed_in_errors(
        ACCOUNT_CANNOT_BACK_UP, (404, "No such backup, or it is no longer at the destination"), DESTINATION_FAILED
    )
    | {200: {"content": {"application/octet-stream": {"schema": {"type": "string", "format": "binary"}}}}},
)
async def download_file(
    destination_id: str,
    file_id: str,
    caller: Caller = Depends(backup_caller),
    session: AsyncSession = Depends(get_db),
) -> StreamingResponse:
    destination = await _own(session, caller.account.id, destination_id)
    file = await session.get(BackupFile, file_id)
    if file is None or file.destination_id != destination_id:
        raise ApiError(404, ErrorCode.backup_file_missing)
    options, name, size = backups.options_of(destination), file.name, file.size
    await session.commit()
    sent = _sent(options, name)
    try:
        if name not in await destinations.existing(options, {name: size}, seconds=CHECK_SECONDS):
            raise DestinationFailed(ErrorCode.backup_file_missing)
        first = await anext(sent)
    except DestinationFailed as failure:
        if failure.code is not ErrorCode.backup_file_missing:
            raise ApiError(502, failure.code) from None
        await session.delete(file)
        await session.commit()
        backups.changed.set()
        raise ApiError(404, failure.code) from None

    return Download(first, sent, media_type="application/octet-stream", headers={"content-length": str(size)})


class Download(StreamingResponse):
    def __init__(self, first: bytes, rest: AsyncGenerator[bytes], **options: Any) -> None:
        super().__init__(self._pieces(first), **options)
        self.rest = rest

    async def _pieces(self, first: bytes) -> AsyncIterator[bytes]:
        yield first
        async for piece in self.rest:
            yield piece

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        try:
            async with asyncio.timeout(backups.TRANSFER_SECONDS):
                await super().__call__(scope, receive, send)
        except TimeoutError:
            logger.warning("A download of a backup took too long and was cut off")
        finally:
            await self.body_iterator.aclose()
            await self.rest.aclose()


async def _sent(options: DestinationOptions, name: str) -> AsyncGenerator[bytes]:
    async with downloads, destinations.download(options, name, seconds=backups.TRANSFER_SECONDS) as pieces:
        async for piece in pieces:
            yield piece
