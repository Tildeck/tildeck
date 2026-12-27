from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Path, Query
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app import clock, teams
from app.db import get_db
from app.models import SharedRecord
from app.protocol import ApiError, ErrorCode, require_protocol
from app.routers.account import Caller, locked_account, signed_in_errors
from app.routers.sync import (
    ANSWER_BYTES,
    MAX_CHANGES,
    MAX_CIPHERTEXT,
    PULL_LIMIT,
    UUID_PATTERN,
    SignedInBeforeTheBody,
)
from app.routers.teams import ACCOUNT_CANNOT_USE_TEAMS, Signature, base64_of, team_caller

router = APIRouter(
    prefix="/api/sync/vaults",
    tags=["shared vaults"],
    dependencies=[Depends(require_protocol)],
    route_class=SignedInBeforeTheBody,
)

VAULT_BYTES = 8 * 1024 * 1024
BYTES_BESIDE_CIPHERTEXT = 400

VaultId = Annotated[str, Path(pattern=UUID_PATTERN)]
NO_SUCH_VAULT = (404, "The account has no such shared vault")


class NewSharedRecord(BaseModel):
    id: str = Field(pattern=UUID_PATTERN)
    version: int = Field(ge=1, le=2**31 - 1)
    deleted: bool
    nonce: Annotated[str, base64_of(24)]
    ct: str = Field(max_length=MAX_CIPHERTEXT, pattern=r"^[A-Za-z0-9+/]+={0,2}$")
    signature: Signature


class SharedRecordView(NewSharedRecord):
    author: str
    revision: int


class SharedPull(BaseModel):
    generation: int
    records: list[SharedRecordView]
    revision: int = Field(description="The cursor to pull from next time")
    more: bool


class SharedPush(BaseModel):
    generation: int = Field(ge=1)
    changes: list[NewSharedRecord] = Field(max_length=MAX_CHANGES)


class SharedConflict(BaseModel):
    id: str
    reason: Literal["version_conflict"]
    current: SharedRecordView | None


class SharedAccepted(BaseModel):
    id: str
    version: int
    revision: int


class SharedPushResult(BaseModel):
    accepted: list[SharedAccepted]
    conflicts: list[SharedConflict]
    revision: int


def _size_of(column):
    return func.octet_length(column) + BYTES_BESIDE_CIPHERTEXT


def _view(record: SharedRecord) -> SharedRecordView:
    return SharedRecordView.model_construct(
        id=record.id,
        version=record.version,
        deleted=record.deleted,
        nonce=record.nonce,
        ct=record.ct,
        signature=record.signature,
        author=record.author,
        revision=record.revision,
    )


@router.get(
    "/{vault_id}/records",
    response_model=SharedPull,
    operation_id="pullSharedRecords",
    summary="The records of a shared vault stored after a revision, in order",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_TEAMS, NO_SUCH_VAULT),
)
async def pull(
    vault_id: VaultId,
    since: int = Query(default=0, ge=0),
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> SharedPull:
    team, vault = await teams.shared_vault(session, vault_id, caller.account.id)
    waiting = (
        await session.execute(
            select(SharedRecord.id, _size_of(SharedRecord.ct))
            .where(SharedRecord.vault_id == vault_id, SharedRecord.revision > since)
            .order_by(SharedRecord.revision)
            .limit(PULL_LIMIT + 1)
        )
    ).all()
    page, size = [], 0
    for record_id, record_size in waiting[:PULL_LIMIT]:
        size += record_size
        if page and size > ANSWER_BYTES:
            break
        page.append(record_id)
    records = (
        await session.scalars(
            select(SharedRecord)
            .where(SharedRecord.vault_id == vault_id, SharedRecord.id.in_(page))
            .order_by(SharedRecord.revision)
        )
    ).all()
    more = len(waiting) > len(page)
    return SharedPull(
        generation=team.vaults[vault_id].generation,
        records=[_view(record) for record in records],
        revision=records[-1].revision if more else max(since, vault.revision),
        more=more,
    )


@router.post(
    "/{vault_id}/records",
    response_model=SharedPushResult,
    operation_id="pushSharedRecords",
    summary="Store changes to a shared vault",
    description="Stores each change that is exactly the next version of its record, and reports the others with the"
    " current record. A change that is in neither list is sent again in a later push.",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_USE_TEAMS,
        NO_SUCH_VAULT,
        (409, "The vault has another generation, or the changes would make it larger than it can be"),
        (422, "A signature does not hold"),
    ),
)
async def push(
    vault_id: VaultId,
    body: SharedPush,
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> SharedPushResult:
    account = await locked_account(session, caller)
    team, vault = await teams.shared_vault(session, vault_id, account.id, to_change=True)
    state = team.vaults[vault_id]
    if state.access[account.id] == "reader":
        raise ApiError(403, ErrorCode.team_role_required)
    if body.generation != state.generation:
        raise ApiError(409, ErrorCode.shared_vault_changed)
    changes = {change.id: change for change in body.changes}
    if len(changes) != len(body.changes):
        raise ApiError(422, ErrorCode.invalid_request)
    for change in body.changes:
        if not teams.record_signature_holds(
            team.members[account.id],
            team_id=vault.team_id,
            vault_id=vault_id,
            generation=state.generation,
            record_id=change.id,
            version=change.version,
            deleted=change.deleted,
            author=account.id,
            nonce=change.nonce,
            ct=change.ct,
            signature=change.signature,
        ):
            raise ApiError(422, ErrorCode.invalid_request)
    existing = {
        record.id: record
        for record in await session.scalars(
            select(SharedRecord).where(SharedRecord.vault_id == vault_id, SharedRecord.id.in_(changes))
        )
    }
    accepted, conflicts, grown, answer_size = [], [], 0, 0
    for change in body.changes:
        current = existing.get(change.id)
        if change.version != (current.version if current else 0) + 1:
            size = len(current.ct) + BYTES_BESIDE_CIPHERTEXT if current else 0
            if not conflicts or answer_size + size <= ANSWER_BYTES:
                answer_size += size
                conflicts.append(
                    SharedConflict(id=change.id, reason="version_conflict", current=_view(current) if current else None)
                )
            continue
        vault.revision += 1
        if current is None:
            current = SharedRecord(vault_id=vault_id, id=change.id)
            session.add(current)
            grown += BYTES_BESIDE_CIPHERTEXT + len(change.ct)
        else:
            grown += len(change.ct) - len(current.ct)
        current.version = change.version
        current.revision = vault.revision
        current.deleted = change.deleted
        current.nonce = change.nonce
        current.ct = change.ct
        current.author = account.id
        current.signature = change.signature
        current.updated_at = clock.now()
        accepted.append(SharedAccepted(id=change.id, version=change.version, revision=vault.revision))
    await session.flush()
    if grown > 0:
        stored = await session.scalar(
            select(func.sum(_size_of(SharedRecord.ct))).where(SharedRecord.vault_id == vault_id)
        )
        if stored > VAULT_BYTES:
            raise ApiError(409, ErrorCode.shared_vault_full)
    revision = vault.revision
    await session.commit()
    return SharedPushResult(accepted=accepted, conflicts=conflicts, revision=revision)
