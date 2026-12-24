"""Changes a signed-in user makes to their own account: a new recovery key, a
new email address, signing out the other devices, and deleting the account."""

from datetime import datetime

from fastapi import APIRouter, Depends, Request, Response
from pydantic import BaseModel, Field, field_validator
from sqlalchemy import delete
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app import accounts, audit, clock, deletion
from app.accounts import Sealed
from app.db import get_db
from app.mailer import email_configured, notify
from app.models import Account, EmailToken
from app.protocol import ApiError, ErrorCode, errors, require_protocol
from app.routers.account import (
    VERIFY_TTL,
    Caller,
    current_device,
    drop_email_change,
    limiter,
    locked_account,
    mail_account,
    new_link,
    prove_owner,
    revoke_others,
    signed_in_device,
)

router = APIRouter(prefix="/api", tags=["account"], dependencies=[Depends(require_protocol)])

ADDRESS_CHANGES_PER_WINDOW = 5


class OwnerProof(BaseModel):
    auth_key: str = Field(description="The authentication key of the current master password")
    totp_code: str | None = Field(default=None, max_length=20, description="Needed when two-factor sign-in is on")

    _key = field_validator("auth_key")(accounts.key32)


class RecoveryKeyChange(OwnerProof):
    recovery_auth_key: str
    wrap_rk: Sealed

    _recovery_key = field_validator("recovery_auth_key")(accounts.key32)


class EmailChange(OwnerProof):
    email: str = Field(max_length=320)


class DeletionResult(BaseModel):
    erase_at: datetime | None = Field(
        default=None, description="Until then the account can be restored; absent when it was erased at once"
    )


class SignedOutDevices(BaseModel):
    count: int


@router.post(
    "/account/recovery-key",
    status_code=204,
    operation_id="replaceRecoveryKey",
    responses=errors((401, "Wrong current credentials"), (403, "Not allowed now"), (429, "Too many requests")),
)
async def replace_recovery_key(
    body: RecoveryKeyChange,
    request: Request,
    caller: Caller = Depends(current_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    """Replaces the recovery key: the old one stops working at once."""
    account = await prove_owner(session, request, caller, body.auth_key, body.totp_code)
    account.recovery_auth_hash = await accounts.hash_key(body.recovery_auth_key)
    account.wrap_rk = body.wrap_rk.model_dump_json()
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="recovery_key_replaced",
        entity="account",
        entity_id=account.id,
    )
    await session.commit()
    await mail_account(request, session, account, "recovery_key_replaced")
    return Response(status_code=204)


async def set_address(session: AsyncSession, account: Account, email: str, *, actor: str, source: str) -> None:
    """Moves the locked account to a confirmed address and commits. Links sent to the old address stop working.
    Raises email_taken when another account has the address."""
    old, account_id = account.email, account.id
    account.email = email
    account.email_verified_at = clock.now()
    try:
        await session.flush()
    except IntegrityError:
        await session.rollback()
        raise ApiError(409, ErrorCode.email_taken) from None
    await session.execute(delete(EmailToken).where(EmailToken.account_id == account_id))
    audit.record(
        session,
        actor=actor,
        source=source,
        action="email_changed",
        entity="account",
        entity_id=account_id,
        old_value=old,
        new_value=email,
    )
    await session.commit()


@router.post(
    "/account/email",
    status_code=204,
    operation_id="changeEmail",
    responses=errors(
        (401, "Wrong current credentials"),
        (403, "Not allowed now"),
        (409, "The account has this address already"),
        (422, "Not an email address"),
        (429, "Too many requests"),
        (503, "The confirmation link cannot be sent"),
    ),
)
async def change_email(
    body: EmailChange,
    request: Request,
    caller: Caller = Depends(current_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    """Sends a confirmation link to the new address and tells the current
    one. Nothing changes until the link is confirmed, within 24 hours. An
    address that belongs to another account gets the same answer; only the
    page behind the link says so, to whoever reads that address's mail."""
    if not await email_configured(session):
        raise ApiError(503, ErrorCode.email_unavailable)
    email = accounts.normalize_email(body.email)
    if not accounts.is_email(email):
        raise ApiError(422, ErrorCode.invalid_email)
    account = await prove_owner(session, request, caller, body.auth_key, body.totp_code)
    if email == account.email:
        raise ApiError(409, ErrorCode.email_taken)
    if not limiter.take(f"address-change:{account.id}", ADDRESS_CHANGES_PER_WINDOW):
        raise ApiError(429, ErrorCode.rate_limited)
    await drop_email_change(session, account)
    link = await new_link(session, account, "email", VERIFY_TTL, new_email=email)
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="email_change_requested",
        entity="account",
        entity_id=account.id,
        new_value=email,
    )
    await session.commit()
    sent = await notify(
        request.app.state.mailer, session, to=email, locale=account.locale, kind="email_confirm", link=link
    )
    if not sent:
        await session.execute(
            delete(EmailToken).where(EmailToken.token_hash == accounts.token_hash(link.rpartition("/")[2]))
        )
        await session.commit()
        raise ApiError(503, ErrorCode.email_unavailable)
    await mail_account(request, session, account, "email_change_requested", email=email)
    return Response(status_code=204)


@router.delete(
    "/account/email",
    status_code=204,
    operation_id="cancelEmailChange",
    responses=errors((401, "Not signed in"), (403, "Not allowed now")),
)
async def cancel_email_change(
    caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> Response:
    """Forgets a new address that was not confirmed yet."""
    await drop_email_change(session, await locked_account(session, caller))
    await session.commit()
    return Response(status_code=204)


@router.post(
    "/account/delete",
    response_model=DeletionResult,
    operation_id="deleteAccount",
    responses=errors((401, "Wrong current credentials"), (403, "Not allowed now"), (429, "Too many requests")),
)
async def delete_account(
    body: OwnerProof,
    request: Request,
    caller: Caller = Depends(signed_in_device),
    session: AsyncSession = Depends(get_db),
) -> DeletionResult:
    """Locks the account at once: no device can sync, and signing in only
    offers to restore it. Its data is erased for good at erase_at."""
    account = await prove_owner(session, request, caller, body.auth_key, body.totp_code)
    await deletion.schedule(session, request.app.state.mailer, account)
    return DeletionResult(erase_at=account.erase_at)


@router.post(
    "/devices/revoke-others",
    response_model=SignedOutDevices,
    operation_id="revokeOtherDevices",
    responses=errors((401, "Not signed in"), (403, "Not allowed now")),
)
async def revoke_other_devices(
    request: Request, caller: Caller = Depends(signed_in_device), session: AsyncSession = Depends(get_db)
) -> SignedOutDevices:
    """Signs out every device of the account but this one, those waiting for
    approval included."""
    account = await locked_account(session, caller)
    count = await revoke_others(session, account, keep=caller.device.id)
    if count:
        audit.record(
            session,
            actor=account.email,
            source="user",
            action="other_devices_revoked",
            entity="account",
            entity_id=account.id,
            new_value=str(count),
        )
        await session.commit()
        await mail_account(request, session, account, "other_devices_revoked", device=caller.device.name)
    return SignedOutDevices(count=count)
