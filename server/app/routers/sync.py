"""The sync API (docs/security-model.md, "Sync").

Records are opaque: an id, a version the client sets, a tombstone flag, and
a nonce and ciphertext the server cannot read. The server enforces that a
change is exactly the next version of its record and stamps it with the
next revision of the account, which is the cursor clients pull from.
"""

from collections.abc import Awaitable, Callable
from typing import Literal

from fastapi import APIRouter, Depends, Query, Request, Response
from fastapi.routing import APIRoute
from pydantic import BaseModel, Field, field_validator, model_validator
from sqlalchemy import func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import defer

from app import accounts, clock
from app.db import async_session, get_db
from app.models import Record
from app.protocol import PROTOCOL_HEADER, PROTOCOL_VERSION, ApiError, ErrorCode, require_protocol
from app.routers.account import Caller, current_device, locked_account, signed_in_device, signed_in_errors


class SignedInBeforeTheBody(APIRoute):
    def get_route_handler(self) -> Callable[[Request], Awaitable[Response]]:
        handle = super().get_route_handler()
        if self.body_field is None:
            return handle

        async def signed_in_first(request: Request) -> Response:
            speaks_ours = request.headers.get(PROTOCOL_HEADER) == str(PROTOCOL_VERSION)
            require_protocol(PROTOCOL_VERSION if speaks_ours else None)
            async with async_session() as session:
                await signed_in_device(request.headers.get("authorization"), session)
            return await handle(request)

        return signed_in_first


router = APIRouter(
    prefix="/api/sync",
    tags=["sync"],
    dependencies=[Depends(require_protocol)],
    route_class=SignedInBeforeTheBody,
)

MAX_CHANGES = 500
MAX_CIPHERTEXT = 1024 * 1024  # base64 characters of one record
PULL_LIMIT = 1000
ANSWER_BYTES = 8 * 1024 * 1024

ACCOUNT_CANNOT_SYNC = (
    403,
    "The email address is not confirmed, or the account is disabled, is being deleted, or has to turn two-factor"
    " sign-in on first",
)

UUID_PATTERN = r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"


class SyncRecord(BaseModel):
    id: str = Field(pattern=UUID_PATTERN)
    version: int = Field(ge=1)
    deleted: bool
    nonce: str | None = None
    ct: str | None = Field(default=None, max_length=MAX_CIPHERTEXT)

    @field_validator("nonce")
    @classmethod
    def _nonce(cls, v: str | None) -> str | None:
        if v is not None:
            accounts._b64(v, length=24)
        return v

    @field_validator("ct")
    @classmethod
    def _ct(cls, v: str | None) -> str | None:
        if v is not None:
            accounts._b64(v, min_length=16)
        return v

    @model_validator(mode="after")
    def _content(self) -> "SyncRecord":
        # A live record always has content. A tombstone has none, or the
        # deletion marker clients seal so that a deletion proves itself
        # (docs/security-model.md, "Sync"); nonce and ct go together.
        if (self.nonce is None) != (self.ct is None):
            raise ValueError("nonce and ct go together")
        if not self.deleted and self.nonce is None:
            raise ValueError("a live record has content")
        return self


class StoredRecord(SyncRecord):
    revision: int


class PullResponse(BaseModel):
    records: list[StoredRecord]
    revision: int = Field(description="The cursor to pull from next time")
    more: bool = Field(description="More records are waiting beyond this page")


class PushRequest(BaseModel):
    changes: list[SyncRecord] = Field(max_length=MAX_CHANGES)


class Accepted(BaseModel):
    id: str
    version: int
    revision: int


class Conflict(BaseModel):
    """A change that was not the next version. current is what the server
    has (absent if the change claimed an existing record that does not exist)."""

    id: str
    reason: Literal["version_conflict"]
    current: StoredRecord | None


class PushResponse(BaseModel):
    accepted: list[Accepted]
    conflicts: list[Conflict]
    revision: int


def _stored(r: Record) -> StoredRecord:
    return StoredRecord(id=r.id, version=r.version, deleted=r.deleted, nonce=r.nonce, ct=r.ct, revision=r.revision)


async def _page_and_whether_more_wait(session: AsyncSession, account_id: str, since: int) -> tuple[list[Record], bool]:
    size = func.coalesce(func.octet_length(Record.ct), 0).label("size")
    waiting = (
        select(Record.id, Record.revision, size)
        .where(Record.account_id == account_id, Record.revision > since)
        .order_by(Record.revision)
        .limit(PULL_LIMIT + 1)
        .subquery()
    )
    measured = select(
        waiting.c.id,
        func.row_number().over(order_by=waiting.c.revision).label("place"),
        func.sum(waiting.c.size).over(order_by=waiting.c.revision).label("size_so_far"),
        func.count().over().label("total"),
    ).subquery()
    rows = (
        await session.execute(
            select(Record, measured.c.total)
            .join(measured, measured.c.id == Record.id)
            .where(
                Record.account_id == account_id,
                measured.c.place <= PULL_LIMIT,
                or_(measured.c.place == 1, measured.c.size_so_far <= ANSWER_BYTES),
            )
            .order_by(Record.revision)
        )
    ).all()
    return [record for record, _ in rows], bool(rows) and len(rows) < rows[0].total


def _verified(caller: Caller) -> None:
    if caller.account.email_verified_at is None:
        raise ApiError(403, ErrorCode.email_not_verified)


@router.get(
    "/records",
    response_model=PullResponse,
    operation_id="pullRecords",
    responses=signed_in_errors(ACCOUNT_CANNOT_SYNC),
)
async def pull(
    since: int = Query(default=0, ge=0),
    caller: Caller = Depends(current_device),
    session: AsyncSession = Depends(get_db),
) -> PullResponse:
    """Every record, tombstones included, stored after revision `since`, in
    revision order."""
    _verified(caller)
    page, more = await _page_and_whether_more_wait(session, caller.account.id, since)
    cursor = page[-1].revision if page else max(since, caller.account.revision)
    return PullResponse(records=[_stored(r) for r in page], revision=cursor, more=more)


@router.post(
    "/records",
    response_model=PushResponse,
    operation_id="pushRecords",
    responses=signed_in_errors(ACCOUNT_CANNOT_SYNC, (422, "Invalid request")),
)
async def push(
    body: PushRequest, caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> PushResponse:
    """Stores each change that is exactly the next version of its record (1
    for a new record) and reports the others as conflicts with the current
    record. Revisions are assigned in one transaction per push, with the
    account row locked, so they never collide or go backwards. An answer
    carries about 8 MiB of current records at most: a change that is in
    neither list was not stored, and is sent again in a later push."""
    _verified(caller)
    account = await locked_account(session, caller)
    ids = [c.id for c in body.changes]
    # Each record at most once per push: the records are loaded once, below,
    # and a second change to a record created in this push would find it
    # missing and be stored as version 1 again.
    if len(set(ids)) != len(ids):
        raise ApiError(422, ErrorCode.invalid_request)
    stored_and_sizes = await session.execute(
        select(Record, func.coalesce(func.octet_length(Record.ct), 0))
        .options(defer(Record.ct, raiseload=True))
        .where(Record.account_id == account.id, Record.id.in_(ids))
    )
    existing, sizes = {}, {}
    for record, size in stored_and_sizes:
        existing[record.id], sizes[record.id] = record, size
    accepted, refused, answer_size = [], [], 0
    for change in body.changes:
        current = existing.get(change.id)
        expected = (current.version if current else 0) + 1
        if change.version != expected:
            size = sizes.get(change.id, 0)
            if not refused or answer_size + size <= ANSWER_BYTES:
                refused.append(change.id)
                answer_size += size
            continue
        account.revision += 1
        if current is None:
            current = Record(account_id=account.id, id=change.id)
            session.add(current)
        current.version = change.version
        current.revision = account.revision
        current.deleted = change.deleted
        current.nonce = change.nonce
        current.ct = change.ct
        current.device_id = caller.device.id
        current.updated_at = clock.now()
        accepted.append(Accepted(id=change.id, version=change.version, revision=account.revision))
    await session.flush()
    current_records = await session.scalars(
        select(Record)
        .where(Record.account_id == account.id, Record.id.in_(refused))
        .execution_options(populate_existing=True)
    )
    current_by_id = {r.id: _stored(r) for r in current_records}
    await session.commit()
    conflicts = [Conflict(id=i, reason="version_conflict", current=current_by_id.get(i)) for i in refused]
    return PushResponse(accepted=accepted, conflicts=conflicts, revision=account.revision)
