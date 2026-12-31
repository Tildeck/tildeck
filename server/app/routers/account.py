"""The account and device API (docs/security-model.md, "Accounts and devices").

Every route here requires the Tildeck-Protocol header. Refusals carry a
stable error code. Nothing here accepts or returns a master password, a
vault key, or plaintext vault data.
"""

from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Literal

import pyotp
from fastapi import APIRouter, Depends, Header, Request, Response
from pydantic import BaseModel, Field, field_validator
from sqlalchemy import delete, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import InstrumentedAttribute
from starlette.background import BackgroundTask

from app import accounts, admins, audit, clock, crypto, deletion, relay, settings_store, teams, totp_policy
from app.accounts import KdfParams, Sealed
from app.db import async_session, get_db
from app.mailer import Mailer, email_configured, notify
from app.models import Account, Device, EmailToken, Invite
from app.protocol import ApiError, ErrorCode, errors, require_protocol

router = APIRouter(prefix="/api", tags=["account"], dependencies=[Depends(require_protocol)])

VERIFY_TTL = timedelta(hours=24)
APPROVE_TTL = timedelta(hours=1)
VERIFICATION_MAILS_PER_WINDOW = 5
ALERT_MAILS_EVERY = timedelta(hours=24)


# --- Request and response bodies ---------------------------------------------


class DeviceInfo(BaseModel):
    id: str = Field(pattern=r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
    name: str = Field(min_length=1, max_length=100)


class NewPassword(BaseModel):
    kdf: KdfParams
    auth_key: str
    wrap_pw: Sealed

    _key = field_validator("auth_key")(accounts.key32)


class PreloginRequest(BaseModel):
    email: str = Field(max_length=320)


class PreloginResponse(BaseModel):
    kdf: KdfParams


class RegisterRequest(BaseModel):
    email: str = Field(max_length=320)
    locale: str = Field(default="en", pattern="^(en|he)$")
    vault_id: str = Field(pattern=r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
    kdf: KdfParams
    auth_key: str
    recovery_auth_key: str
    wrap_pw: Sealed
    wrap_rk: Sealed
    device: DeviceInfo
    invite_code: str | None = Field(default=None, max_length=100, description="An invitation from an administrator")

    _keys = field_validator("auth_key", "recovery_auth_key")(accounts.key32)


class VaultKeys(BaseModel):
    """What a device needs to open the vault with the master password."""

    vault_id: str
    kdf: KdfParams
    wrap_pw: Sealed


class SignedIn(BaseModel):
    """A device that may open the vault: its token and the wrapped key."""

    device_token: str
    email_verified: bool
    totp_setup_required: bool = Field(
        default=False, description="The device can only turn two-factor sign-in on; it cannot sync before that"
    )
    vault: VaultKeys


class SigninResult(BaseModel):
    """The answer to a sign-in: either the device is active (signed_in) or it
    waits for approval (pending). One shape, so clients switch on status."""

    status: Literal["active", "pending"]
    signed_in: SignedIn | None = None
    device_id: str | None = None
    claim_token: str | None = None
    approval_code: str | None = Field(default=None, description="Shown on this device and typed where it is approved")
    email_approval: bool | None = Field(default=None, description="An approval link was sent by email")


class SigninRequest(BaseModel):
    email: str = Field(max_length=320)
    auth_key: str
    device: DeviceInfo
    totp_code: str | None = Field(default=None, max_length=20, description="Needed when two-factor sign-in is on")

    _key = field_validator("auth_key")(accounts.key32)


class ClaimRequest(BaseModel):
    device_id: str
    claim_token: str = Field(max_length=100)


class ApproveRequest(BaseModel):
    code: str = Field(max_length=20, description="The code that the waiting device shows")


class DeviceView(BaseModel):
    id: str
    name: str
    status: Literal["pending", "active", "revoked"]
    created_at: datetime
    last_seen_at: datetime | None
    current: bool


class AccountView(BaseModel):
    email: str
    email_verified: bool
    locale: str
    totp_enabled: bool
    totp_required: bool = Field(default=False, description="This server requires two-factor sign-in")
    totp_required_from: datetime | None = Field(
        default=None,
        description="When this device stops syncing unless two-factor sign-in is turned on; absent when it is on",
    )
    email_change_available: bool = Field(default=False, description="This server can send the confirmation link")
    relay_agents_available: bool = Field(default=False, description="This server lets accounts use relay agents")
    teams_available: bool = Field(default=False, description="This server lets accounts use teams")
    pending_email: str | None = Field(default=None, description="A new address waiting to be confirmed")
    deletion_days: int = Field(default=0, description="Days a deleted account can be restored; 0 erases at once")
    approval_code_required: bool = Field(default=False, description="Approving a device needs the code that it shows")
    devices: list[DeviceView]


class PasswordChange(BaseModel):
    auth_key: str
    new: NewPassword
    keep_other_devices: bool = False
    totp_code: str | None = Field(default=None, max_length=20)

    _key = field_validator("auth_key")(accounts.key32)


class RecoveryStart(BaseModel):
    email: str = Field(max_length=320)
    recovery_auth_key: str
    totp_code: str | None = Field(default=None, max_length=20)

    _key = field_validator("recovery_auth_key")(accounts.key32)


class RecoveryWrap(BaseModel):
    vault_id: str
    wrap_rk: Sealed
    erase_at: datetime | None = Field(
        default=None, description="The account is to be erased then; completing the recovery takes that back"
    )


class RecoveryComplete(RecoveryStart):
    new: NewPassword
    device: DeviceInfo


class TotpEnrollment(BaseModel):
    """A new secret for an authenticator app: as text, as an otpauth
    address, and as a QR code image."""

    secret: str
    uri: str
    qr_image: str


class TotpCode(BaseModel):
    code: str = Field(max_length=20)


# --- Helpers -----------------------------------------------------------------

limiter = accounts.RateLimiter()


async def limit_attempts(session: AsyncSession, request: Request, email: str | None = None) -> None:
    per_address = int(await settings_store.get_value(session, "signin_limit_per_address") or 30)
    if not limiter.take(f"addr:{accounts.client_address(request)}", per_address):
        raise ApiError(429, ErrorCode.rate_limited)
    if email is not None:
        per_account = int(await settings_store.get_value(session, "signin_limit_per_account") or 10)
        if not limiter.take(_key_attempts(request, email), per_account):
            raise ApiError(429, ErrorCode.rate_limited)


@dataclass(frozen=True)
class Alert:
    kind: str
    threshold: str
    mailed_at: InstrumentedAttribute[datetime | None]


SIGNIN_FAILURES = Alert("signin_failures", "signin_alert_failures", Account.signin_failures_mailed_at)
CODES_FAILED = Alert("signin_codes_failed", "signin_alert_codes", Account.signin_codes_failed_mailed_at)


def _key_attempts(request: Request, email: str) -> str:
    return f"acct:{email}|{accounts.client_address(request)}"


def _key_was_right(request: Request, email: str) -> None:
    limiter.give_back(_key_attempts(request, email))


async def _refusal(session: AsyncSession, request: Request, email: str, code: ErrorCode, alert: Alert) -> ApiError:
    failures = f"{alert.kind}:{email}"
    limiter.hit(failures)
    enough = limiter.exceeded(failures, int(await settings_store.get_value(session, alert.threshold)))
    warn = BackgroundTask(_warn_owner, request.app.state.mailer, email, alert) if enough else None
    return ApiError(401, code, after_answer=warn)


async def _warn_owner(mailer: Mailer, email: str, alert: Alert) -> None:
    mailed_at, now = alert.mailed_at, clock.now()
    async with async_session() as session:
        claimed = await session.execute(
            update(Account)
            .where(
                Account.email == email,
                Account.email_verified_at.is_not(None),
                Account.disabled_at.is_(None),
                or_(mailed_at.is_(None), mailed_at <= now - ALERT_MAILS_EVERY),
            )
            .values({mailed_at: now})
            .returning(Account.id, Account.locale, Account.totp_secret_encrypted)
        )
        account = claimed.one_or_none()
        await session.commit()
        if account is None:
            return
        without_totp = alert is SIGNIN_FAILURES and account.totp_secret_encrypted is None
        kind = "signin_failures_without_totp" if without_totp else alert.kind
        if not await notify(mailer, session, to=email, locale=account.locale, kind=kind):
            await session.execute(update(Account).where(Account.id == account.id).values({mailed_at: None}))
            await session.commit()


async def _matching_step(
    session: AsyncSession, attempts: str, secret_encrypted: str, code: str, last_step: int | None
) -> int | None:
    limit = int(await settings_store.get_value(session, "signin_limit_per_account") or 10)
    if not limiter.take(attempts, limit):
        raise ApiError(429, ErrorCode.rate_limited)
    step = admins.totp_step(crypto.decrypt(secret_encrypted), code, last_step)
    if step is not None:
        limiter.give_back(attempts)
    return step


async def _lock(session: AsyncSession, account_id: str) -> Account | None:
    """The account, read again and locked until the transaction ends, so
    every check after this rests on its current state; None when it was
    deleted meanwhile. FOR NO KEY UPDATE: inserts that reference the account
    (devices, links, records) do not wait on it, a delete does. A
    transaction that also locks devices locks the account first."""
    return await session.scalar(
        select(Account)
        .where(Account.id == account_id)
        .with_for_update(key_share=True)
        .execution_options(populate_existing=True)
    )


async def _lock_device(session: AsyncSession, device_id: str) -> Device | None:
    """The device, read again and locked until the transaction ends; None
    when there is none. Taken after the account's lock."""
    return await session.scalar(
        select(Device).where(Device.id == device_id).with_for_update().execution_options(populate_existing=True)
    )


async def _second_factor(
    session: AsyncSession,
    request: Request,
    account: Account,
    code: str | None,
    wrong: ErrorCode,
    *,
    attempts: str,
    password_was_right: bool,
    use: bool,
) -> None:
    if account.totp_secret_encrypted is None:
        return
    if not code:
        raise ApiError(401, ErrorCode.totp_required)
    step = await _matching_step(session, attempts, account.totp_secret_encrypted, code, account.totp_last_step)
    if step is None:
        audit.record(
            session, actor=account.email, source="user", action="totp_failed", entity="account", entity_id=account.id
        )
        await session.commit()
        if password_was_right:
            raise await _refusal(session, request, account.email, wrong, CODES_FAILED)
        raise ApiError(401, wrong)
    if use:
        account.totp_last_step = step


async def _signin_code(
    session: AsyncSession, request: Request, account: Account, code: str | None, *, use: bool = True
) -> None:
    await _second_factor(
        session,
        request,
        account,
        code,
        ErrorCode.invalid_credentials,
        attempts=f"totp:signin:{account.id}",
        password_was_right=True,
        use=use,
    )


def _device_code_attempts(caller: Caller) -> str:
    return f"totp:device:{caller.device.id}"


def _vault_keys(account: Account) -> VaultKeys:
    return VaultKeys(
        vault_id=account.vault_id,
        kdf=KdfParams(alg="argon2id13", ops=account.kdf_ops, mem=account.kdf_mem, salt=account.kdf_salt),
        wrap_pw=Sealed.model_validate_json(account.wrap_pw),
    )


async def mail_account(request: Request, session: AsyncSession, account: Account, kind: str, **values: str) -> bool:
    return await notify(request.app.state.mailer, session, to=account.email, locale=account.locale, kind=kind, **values)


async def new_link(
    session: AsyncSession,
    account: Account,
    purpose: str,
    ttl: timedelta,
    device: Device | None = None,
    new_email: str | None = None,
) -> str:
    token, token_hash = accounts.new_token()
    session.add(
        EmailToken(
            token_hash=token_hash,
            purpose=purpose,
            account_id=account.id,
            device_id=device.id if device else None,
            new_email=new_email,
            expires_at=accounts.expires_in(ttl),
        )
    )
    base = (await settings_store.get_value(session, "public_url") or "").rstrip("/")
    return f"{base}/links/{purpose}/{token}"


def _issue_token(device: Device) -> str:
    token, token_hash = accounts.new_token()
    device.token_hash = token_hash
    device.last_seen_at = device.signed_in_at = clock.now()
    return token


async def _signed_in(session: AsyncSession, account: Account, device: Device, token: str) -> SignedIn:
    return SignedIn(
        device_token=token,
        email_verified=account.email_verified_at is not None,
        totp_setup_required=await totp_policy.is_blocked(session, account, device),
        vault=_vault_keys(account),
    )


async def _token_live(session: AsyncSession, device: Device) -> bool:
    """Whether the device holds a token that still works: one was issued and
    the device has not been idle past the limit."""
    if device.token_hash is None:
        return False
    idle_days = int(await settings_store.get_value(session, "device_idle_days") or 90)
    return device.last_seen_at is None or clock.now() - device.last_seen_at <= timedelta(days=idle_days)


async def _account_by_email(session: AsyncSession, email: str) -> Account | None:
    return await session.scalar(select(Account).where(Account.email == accounts.normalize_email(email)))


@dataclass
class Caller:
    """The authenticated device and its account, for a request."""

    account: Account
    device: Device


def presented_hash(authorization: str | None) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise ApiError(401, ErrorCode.unauthorized)
    return accounts.token_hash(authorization.removeprefix("Bearer ").strip())


async def account_in_service(session: AsyncSession, account_id: str) -> Account:
    account = await session.get(Account, account_id)
    if account is None or account.disabled_at is not None:
        raise ApiError(403, ErrorCode.account_disabled)
    _refuse_scheduled(account)
    return account


async def caller_of(session: AsyncSession, authorization: str | None) -> Caller:
    device = await session.scalar(select(Device).where(Device.token_hash == presented_hash(authorization)))
    if device is None or device.status != "active":
        raise ApiError(401, ErrorCode.unauthorized)
    account = await account_in_service(session, device.account_id)
    idle_days = int(await settings_store.get_value(session, "device_idle_days") or 90)
    if device.last_seen_at and clock.now() - device.last_seen_at > timedelta(days=idle_days):
        device.token_hash = None
        await session.commit()
        raise ApiError(401, ErrorCode.token_expired)
    device.last_seen_at = clock.now()
    await session.commit()
    return Caller(account=account, device=device)


async def signed_in_device(
    authorization: str | None = Header(default=None),
    session: AsyncSession = Depends(get_db),
) -> Caller:
    return await caller_of(session, authorization)


async def _refuse_without_required_totp(session: AsyncSession, caller: Caller) -> None:
    if await totp_policy.is_blocked(session, caller.account, caller.device):
        raise ApiError(403, ErrorCode.totp_setup_required)


async def current_device(caller: Caller = Depends(signed_in_device), session: AsyncSession = Depends(get_db)) -> Caller:
    await _refuse_without_required_totp(session, caller)
    return caller


def refuse_unverified(caller: Caller) -> None:
    if caller.account.email_verified_at is None:
        raise ApiError(403, ErrorCode.email_not_verified)


async def syncing_caller(session: AsyncSession, authorization: str | None) -> Caller:
    caller = await caller_of(session, authorization)
    await _refuse_without_required_totp(session, caller)
    refuse_unverified(caller)
    return caller


def _refuse_scheduled(account: Account) -> None:
    if deletion.is_scheduled(account):
        raise ApiError(403, ErrorCode.account_deletion_scheduled, erase_at=account.erase_at)


async def locked_account(session: AsyncSession, caller: Caller) -> Account:
    """The caller's account and then its device, read again and locked until
    the transaction ends, for a change to the account: the change decides
    from their current state, and a revoke of the device waits for it. A
    device revoked, signed in again, or recovered since the request was
    authenticated, or an account deleted, gets the answer the same request
    gets an instant later: unauthorized; a disabled account: account_disabled."""
    presented = caller.device.token_hash
    account = await _lock(session, caller.account.id)
    device = await _lock_device(session, caller.device.id)
    if account is None or device is None or device.status != "active" or device.token_hash != presented:
        raise ApiError(401, ErrorCode.unauthorized)
    if account.disabled_at is not None:
        raise ApiError(403, ErrorCode.account_disabled)
    _refuse_scheduled(account)
    return account


async def prove_owner(
    session: AsyncSession, request: Request, caller: Caller, auth_key: str, totp_code: str | None
) -> Account:
    email = caller.account.email
    await limit_attempts(session, request, email)
    account = await locked_account(session, caller)
    if not await accounts.verify_key(account.auth_key_hash, auth_key):
        audit.record(
            session,
            actor=account.email,
            source="user",
            action="account_change_refused",
            entity="account",
            entity_id=account.id,
        )
        await session.commit()
        raise await _refusal(session, request, email, ErrorCode.invalid_credentials, SIGNIN_FAILURES)
    _key_was_right(request, email)
    await _second_factor(
        session,
        request,
        account,
        totp_code,
        ErrorCode.invalid_credentials,
        attempts=_device_code_attempts(caller),
        password_was_right=True,
        use=True,
    )
    return account


async def drop_email_change(session: AsyncSession, account: Account) -> None:
    await session.execute(delete(EmailToken).where(EmailToken.account_id == account.id, EmailToken.purpose == "email"))


ACCOUNT_REFUSED = (403, "The account is disabled or is being deleted")


def signed_in_errors(*codes: tuple[int, str]) -> dict:
    return errors(
        (401, "Not signed in"),
        (403, "The account is disabled, is being deleted, or has to turn two-factor sign-in on first"),
        *codes,
    )


# --- Routes ------------------------------------------------------------------


@router.post(
    "/account/prelogin",
    response_model=PreloginResponse,
    operation_id="prelogin",
    responses=errors((429, "Too many requests")),
)
async def prelogin(
    body: PreloginRequest, request: Request, session: AsyncSession = Depends(get_db)
) -> PreloginResponse:
    """The KDF parameters for an address. An address without an account gets
    stable made-up parameters, so the answer does not reveal which exist."""
    await limit_attempts(session, request)
    account = await _account_by_email(session, body.email)
    if account is None:
        return PreloginResponse(
            kdf=KdfParams(alg="argon2id13", **accounts.DEFAULT_KDF, salt=accounts.fake_salt(body.email))
        )
    return PreloginResponse(
        kdf=KdfParams(alg="argon2id13", ops=account.kdf_ops, mem=account.kdf_mem, salt=account.kdf_salt)
    )


@router.post(
    "/account/register",
    response_model=SignedIn,
    status_code=201,
    operation_id="register",
    responses=errors(
        (403, "Registration is not open"),
        (409, "The address has an account"),
        (422, "Invalid request"),
        (429, "Too many requests"),
    ),
)
async def register(body: RegisterRequest, request: Request, session: AsyncSession = Depends(get_db)) -> SignedIn:
    """Creates an account and signs in the registering device, which created
    the vault. Syncing waits until the email address is confirmed."""
    await limit_attempts(session, request)
    email = accounts.normalize_email(body.email)
    if not accounts.is_email(email):
        raise ApiError(422, ErrorCode.invalid_email)
    mode = await settings_store.get_value(session, "registration_mode")
    if mode == "closed":
        raise ApiError(403, ErrorCode.registration_closed)
    invite = await _invite_for(session, body.invite_code, email) if body.invite_code else None
    if mode == "invite" and invite is None:
        raise ApiError(403, ErrorCode.registration_invite_required)
    # An invitation confirms the address, so it needs no email to verify.
    if invite is None and not await email_configured(session):
        raise ApiError(403, ErrorCode.registration_needs_email)
    if await _account_by_email(session, email) is not None:
        raise ApiError(409, ErrorCode.email_taken)
    if await session.get(Device, body.device.id) is not None:
        raise ApiError(409, ErrorCode.device_revoked)

    account = Account(
        id=accounts.new_id(),
        email=email,
        locale=body.locale,
        vault_id=body.vault_id,
        kdf_ops=body.kdf.ops,
        kdf_mem=body.kdf.mem,
        kdf_salt=body.kdf.salt,
        auth_key_hash=await accounts.hash_key(body.auth_key),
        recovery_auth_hash=await accounts.hash_key(body.recovery_auth_key),
        wrap_pw=body.wrap_pw.model_dump_json(),
        wrap_rk=body.wrap_rk.model_dump_json(),
    )
    if invite is not None:
        account.email_verified_at = clock.now()
        invite.used_at = clock.now()
    session.add(account)
    device = Device(
        id=body.device.id, account_id=account.id, name=body.device.name, status="active", approved_at=clock.now()
    )
    session.add(device)
    token = _issue_token(device)
    await _claim_address(session, email)
    link = None if invite is not None else await new_link(session, account, "verify", VERIFY_TTL)
    audit.record(
        session,
        actor=email,
        source="user",
        action="account_registered",
        entity="account",
        entity_id=account.id,
        new_value="invited" if invite is not None else None,
    )
    await session.commit()
    if link is not None:
        await mail_account(request, session, account, "verify", link=link)
    return await _signed_in(session, account, device, token)


async def _claim_address(session: AsyncSession, email: str) -> None:
    try:
        await session.flush()
    except IntegrityError:
        await session.rollback()
        if await _account_by_email(session, email) is not None:
            raise ApiError(409, ErrorCode.email_taken) from None
        raise


async def _invite_for(session: AsyncSession, code: str, email: str) -> Invite:
    """The unused, unexpired invitation with this code for this address.
    Locked, so two registrations cannot both use it."""
    invite = await session.scalar(
        select(Invite).where(Invite.code_hash == accounts.token_hash(code.strip())).with_for_update()
    )
    if (
        invite is None
        or invite.used_at is not None
        or invite.revoked_at is not None
        or invite.expires_at <= clock.now()
        or invite.email != email
    ):
        raise ApiError(403, ErrorCode.invalid_invite)
    return invite


@router.post(
    "/account/signin",
    response_model=SigninResult,
    operation_id="signin",
    responses={202: {"model": SigninResult, "description": "The device waits for approval"}}
    | errors(
        (401, "Wrong credentials"),
        ACCOUNT_REFUSED,
        (409, "This device was revoked"),
        (429, "Too many requests"),
    ),
)
async def signin(
    body: SigninRequest, request: Request, response: Response, session: AsyncSession = Depends(get_db)
) -> SigninResult:
    """An active device whose token expired receives a new one and the wrapped
    vault key. A device the account does not know, one whose token still works,
    and one that has not collected its approval wait for approval: the device
    gets a one-time claim token and the code to show, and nothing else, until
    another device or an email link approves it with that code."""
    account = await _first_factor(session, request, body)
    if deletion.is_scheduled(account):
        await _signin_code(session, request, account, body.totp_code, use=False)
        _refuse_scheduled(account)
    await _signin_code(session, request, account, body.totp_code)
    return await _sign_in(session, request, response, account, body.device)


async def _first_factor(session: AsyncSession, request: Request, body: SigninRequest) -> Account:
    email = accounts.normalize_email(body.email)
    await limit_attempts(session, request, email)
    account = await _account_by_email(session, email)
    ok = await accounts.verify_key(account.auth_key_hash if account else None, body.auth_key)
    if account is not None and ok:
        verified = account.auth_key_hash
        account = await _lock(session, account.id)
        if account is not None and account.auth_key_hash != verified:
            ok = await accounts.verify_key(account.auth_key_hash, body.auth_key)
    if account is None or not ok or account.email != email or deletion.is_due(account):
        audit.record(
            session,
            actor=email,
            source="user",
            action="signin_failed",
            entity="account",
            entity_id=account.id if account else None,
        )
        await session.commit()
        raise await _refusal(session, request, email, ErrorCode.invalid_credentials, SIGNIN_FAILURES)
    _key_was_right(request, email)
    if account.disabled_at is not None:
        await _signin_code(session, request, account, body.totp_code)
        raise ApiError(403, ErrorCode.account_disabled)
    return account


async def _sign_in(
    session: AsyncSession,
    request: Request,
    response: Response,
    account: Account,
    info: DeviceInfo,
    held_token: str | None = None,
) -> SigninResult:
    email = account.email
    device = await _lock_device(session, info.id)
    if device is not None and device.account_id != account.id:
        raise ApiError(409, ErrorCode.device_revoked)
    if device is not None and device.status == "revoked":
        raise ApiError(409, ErrorCode.device_revoked)
    approval_uncollected = device is not None and device.claim_token_hash is not None
    signed_in = device is not None and await _token_live(session, device)
    still_signed_in = signed_in and held_token is not None and device.token_hash == accounts.token_hash(held_token)
    if (
        device is not None
        and device.status == "active"
        and (approval_uncollected or (signed_in and not still_signed_in))
    ):
        device.status, device.token_hash = "pending", None
        audit.record(
            session,
            actor=email,
            source="user",
            action="device_reapproval",
            entity="device",
            entity_id=device.id,
            new_value=device.name,
        )
    elif device is not None and device.status == "active":
        token = held_token if still_signed_in else _issue_token(device)
        await session.commit()
        return SigninResult(
            status="active",
            signed_in=await _signed_in(session, account, device, token),
        )

    if device is None:
        device = Device(id=info.id, account_id=account.id, name=info.name, status="pending")
        session.add(device)
        audit.record(
            session,
            actor=email,
            source="user",
            action="device_pending",
            entity="device",
            entity_id=device.id,
            new_value=device.name,
        )
    claim, claim_hash = accounts.new_token()
    device.claim_token_hash = claim_hash
    emailed = False
    if account.email_verified_at is not None:
        link = await new_link(session, account, "approve", APPROVE_TTL, device)
        await session.commit()
        emailed = await mail_account(request, session, account, "approve", device=device.name, link=link)
    await session.commit()
    response.status_code = 202
    return SigninResult(
        status="pending",
        device_id=device.id,
        claim_token=claim,
        approval_code=accounts.approval_code(claim_hash),
        email_approval=emailed,
    )


@router.post(
    "/account/restore",
    response_model=SigninResult,
    operation_id="restoreAccount",
    responses={202: {"model": SigninResult, "description": "Restored; the device waits for approval"}}
    | errors(
        (401, "Wrong credentials"),
        ACCOUNT_REFUSED,
        (409, "The account is not being deleted, or this device was revoked"),
        (429, "Too many requests"),
    ),
)
async def restore_account(
    body: SigninRequest,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
    session: AsyncSession = Depends(get_db),
) -> SigninResult:
    """Takes the deletion of an account back and signs the device in, with
    the same answer as a sign-in. A device that kept its token sends it too
    and needs no new approval; the other devices' tokens work again."""
    account = await _first_factor(session, request, body)
    if not deletion.is_scheduled(account):
        raise ApiError(409, ErrorCode.deletion_not_scheduled)
    await _signin_code(session, request, account, body.totp_code)
    deletion.restore(session, account, actor=account.email, source="user")
    held = authorization.removeprefix("Bearer ").strip() if authorization else None
    result = await _sign_in(session, request, response, account, body.device, held)
    await mail_account(request, session, account, "account_restored")
    return result


@router.post(
    "/devices/claim",
    response_model=SignedIn,
    operation_id="claimDevice",
    responses=errors(
        (401, "Wrong claim token"), ACCOUNT_REFUSED, (409, "Not approved yet"), (429, "Too many requests")
    ),
)
async def claim(body: ClaimRequest, request: Request, session: AsyncSession = Depends(get_db)) -> SignedIn:
    """The pending device collects its approval with the claim token only it
    has: its device token and the wrapped vault key."""
    # A waiting device asks every few seconds, so only wrong claim tokens
    # count against the address's limit.
    per_address = int(await settings_store.get_value(session, "signin_limit_per_address") or 30)
    address_key = f"addr:{accounts.client_address(request)}"
    if limiter.exceeded(address_key, per_address):
        raise ApiError(429, ErrorCode.rate_limited)

    def check(device: Device | None) -> Device:
        if (
            device is None
            or device.claim_token_hash is None
            or device.claim_token_hash != accounts.token_hash(body.claim_token)
        ):
            limiter.hit(address_key)
            raise ApiError(401, ErrorCode.invalid_token)
        if device.status == "pending":
            raise ApiError(409, ErrorCode.device_pending)
        if device.status != "active":
            raise ApiError(409, ErrorCode.device_revoked)
        return device

    # Checked first without a lock, so wrong tokens and a device still
    # waiting never wait on one. Then the account and the device are locked
    # and checked again: two claims with one token cannot both pass, and a
    # disable, revoke, or recovery that came first is seen.
    device = check(await session.get(Device, body.device_id))
    account = await _lock(session, device.account_id)
    device = check(await _lock_device(session, device.id))
    if account is None or account.disabled_at is not None:
        raise ApiError(403, ErrorCode.account_disabled)
    _refuse_scheduled(account)
    device.claim_token_hash = None
    token = _issue_token(device)
    await session.commit()
    return await _signed_in(session, account, device, token)


@router.get("/account", response_model=AccountView, operation_id="getAccount", responses=signed_in_errors())
async def get_account(
    caller: Caller = Depends(signed_in_device), session: AsyncSession = Depends(get_db)
) -> AccountView:
    devices = (
        await session.scalars(select(Device).where(Device.account_id == caller.account.id).order_by(Device.created_at))
    ).all()
    pending_email = await session.scalar(
        select(EmailToken.new_email).where(
            EmailToken.account_id == caller.account.id,
            EmailToken.purpose == "email",
            EmailToken.used_at.is_(None),
            EmailToken.expires_at > clock.now(),
        )
    )
    return AccountView(
        email=caller.account.email,
        email_verified=caller.account.email_verified_at is not None,
        locale=caller.account.locale,
        totp_enabled=caller.account.totp_secret_encrypted is not None,
        totp_required=await totp_policy.is_required(session),
        totp_required_from=await totp_policy.setup_deadline(session, caller.account, caller.device),
        email_change_available=await email_configured(session),
        relay_agents_available=await relay.is_on(session),
        teams_available=await teams.is_on(session),
        pending_email=pending_email,
        deletion_days=(await settings_store.get_days(session, "account_deletion_days")).days,
        approval_code_required=True,
        devices=[
            DeviceView(
                id=d.id,
                name=d.name,
                status=d.status,
                created_at=d.created_at,
                last_seen_at=d.last_seen_at,
                current=d.id == caller.device.id,
            )
            for d in devices
        ],
    )


@router.post(
    "/account/totp/start",
    response_model=TotpEnrollment,
    operation_id="startTotp",
    responses=signed_in_errors((409, "Two-factor sign-in is already on")),
)
async def start_totp(
    caller: Caller = Depends(signed_in_device), session: AsyncSession = Depends(get_db)
) -> TotpEnrollment:
    """A new secret for two-factor sign-in. Nothing changes until a code
    from it is confirmed."""
    account = await locked_account(session, caller)
    if account.totp_secret_encrypted is not None:
        raise ApiError(409, ErrorCode.totp_already_enabled)
    secret = pyotp.random_base32()
    account.totp_pending_encrypted = crypto.encrypt(secret)
    await session.commit()
    uri = admins.otpauth_uri(secret, account.email)
    return TotpEnrollment(secret=secret, uri=uri, qr_image=admins.qr_image(uri))


@router.post(
    "/account/totp/confirm",
    status_code=204,
    operation_id="confirmTotp",
    responses=signed_in_errors(
        (401, "Not signed in or a wrong code"), (409, "No secret is being set up"), (429, "Too many requests")
    ),
)
async def confirm_totp(
    body: TotpCode,
    request: Request,
    caller: Caller = Depends(signed_in_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    """Turns two-factor sign-in on with a code from the new secret."""
    await limit_attempts(session, request)
    account = await locked_account(session, caller)
    if account.totp_secret_encrypted is not None:
        raise ApiError(409, ErrorCode.totp_already_enabled)
    if account.totp_pending_encrypted is None:
        raise ApiError(409, ErrorCode.totp_not_enabled)
    step = await _matching_step(session, _device_code_attempts(caller), account.totp_pending_encrypted, body.code, None)
    if step is None:
        raise ApiError(401, ErrorCode.invalid_totp)
    account.totp_secret_encrypted, account.totp_pending_encrypted, account.totp_last_step = (
        account.totp_pending_encrypted,
        None,
        step,
    )
    audit.record(
        session, actor=account.email, source="user", action="totp_enabled", entity="account", entity_id=account.id
    )
    await session.commit()
    await mail_account(request, session, account, "totp_enabled")
    return Response(status_code=204)


@router.post(
    "/account/totp/disable",
    status_code=204,
    operation_id="disableTotp",
    responses=signed_in_errors(
        (401, "Not signed in or a wrong code"),
        (409, "Two-factor sign-in is off, or this server requires it"),
        (429, "Too many requests"),
    ),
)
async def disable_totp(
    body: TotpCode,
    request: Request,
    caller: Caller = Depends(signed_in_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    """Turns two-factor sign-in off; a current code proves the authenticator."""
    await limit_attempts(session, request)
    account = await locked_account(session, caller)
    if account.totp_secret_encrypted is None:
        raise ApiError(409, ErrorCode.totp_not_enabled)
    if await totp_policy.is_required(session):
        raise ApiError(409, ErrorCode.totp_required_by_server)
    await _second_factor(
        session,
        request,
        account,
        body.code,
        ErrorCode.invalid_totp,
        attempts=_device_code_attempts(caller),
        password_was_right=False,
        use=True,
    )
    account.totp_secret_encrypted = account.totp_pending_encrypted = account.totp_last_step = None
    audit.record(
        session, actor=account.email, source="user", action="totp_disabled", entity="account", entity_id=account.id
    )
    await session.commit()
    await mail_account(request, session, account, "totp_disabled")
    return Response(status_code=204)


async def _own_device(session: AsyncSession, caller: Caller, device_id: str) -> Device:
    device = await session.get(Device, device_id)
    if device is None or device.account_id != caller.account.id:
        raise ApiError(404, ErrorCode.device_not_found)
    return device


async def approve_device(
    request: Request, session: AsyncSession, account: Account, device_id: str, code: str, actor: str
) -> None:
    device = await _lock_device(session, device_id)
    if device is None or device.account_id != account.id:
        raise ApiError(404, ErrorCode.device_not_found)
    if device.status != "pending":
        raise ApiError(409, ErrorCode.device_revoked if device.status == "revoked" else ErrorCode.invalid_token)
    if not accounts.is_approval_code(code, device.claim_token_hash):
        raise ApiError(403, ErrorCode.wrong_approval_code)
    device.status = "active"
    device.approved_at = clock.now()
    audit.record(
        session,
        actor=actor,
        source="user",
        action="device_approved",
        entity="device",
        entity_id=device.id,
        new_value=device.name,
    )
    await session.commit()
    await mail_account(request, session, account, "device_added", device=device.name)


@router.post(
    "/devices/{device_id}/approve",
    status_code=204,
    operation_id="approveDevice",
    responses=errors(
        (401, "Not signed in"), (403, "Wrong code, or account refused"), (404, "No such device"), (409, "Not pending")
    ),
)
async def approve(
    device_id: str,
    body: ApproveRequest,
    request: Request,
    caller: Caller = Depends(current_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    account = await locked_account(session, caller)
    await approve_device(request, session, account, device_id, body.code, account.email)
    return Response(status_code=204)


@router.post(
    "/devices/{device_id}/revoke",
    status_code=204,
    operation_id="revokeDevice",
    responses=signed_in_errors((404, "No such device")),
)
async def revoke(
    device_id: str,
    request: Request,
    caller: Caller = Depends(signed_in_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    """Revokes a device (the current one signs out). Its token stops working
    immediately."""
    device = await _own_device(session, caller, device_id)
    await revoke_device(request, session, caller.account, device, actor=caller.account.email, source="user")
    return Response(status_code=204)


async def revoke_device(
    request: Request, session: AsyncSession, account: Account, device: Device, *, actor: str, source: str
) -> None:
    """Revokes a device: its token stops working at once, the change is
    logged, and the account is told by email. Used by the account's own
    devices and by administrators."""
    if device.status == "revoked":
        return
    device.status = "revoked"
    device.revoked_at = clock.now()
    device.token_hash = None
    device.claim_token_hash = None
    audit.record(
        session,
        actor=actor,
        source=source,
        action="device_revoked",
        entity="device",
        entity_id=device.id,
        new_value=device.name,
    )
    await session.commit()
    await mail_account(request, session, account, "device_revoked", device=device.name)


@router.post(
    "/account/verify-email/resend",
    status_code=204,
    operation_id="resendVerification",
    responses=signed_in_errors((429, "Too many requests"), (503, "The email was not sent")),
)
async def resend_verification(
    request: Request, caller: Caller = Depends(signed_in_device), session: AsyncSession = Depends(get_db)
) -> Response:
    if caller.account.email_verified_at is None:
        await limit_attempts(session, request)
        if not await email_configured(session):
            raise ApiError(503, ErrorCode.email_unavailable)
        if not limiter.take(f"verification:{caller.account.id}", VERIFICATION_MAILS_PER_WINDOW):
            raise ApiError(429, ErrorCode.rate_limited)
        link = await new_link(session, caller.account, "verify", VERIFY_TTL)
        await session.commit()
        if not await mail_account(request, session, caller.account, "verify", link=link):
            raise ApiError(503, ErrorCode.email_unavailable)
    return Response(status_code=204)


async def _set_password(session: AsyncSession, account: Account, new: NewPassword) -> None:
    account.kdf_ops = new.kdf.ops
    account.kdf_mem = new.kdf.mem
    account.kdf_salt = new.kdf.salt
    account.auth_key_hash = await accounts.hash_key(new.auth_key)
    account.wrap_pw = new.wrap_pw.model_dump_json()
    await drop_email_change(session, account)


async def revoke_others(session: AsyncSession, account: Account, keep: str | None) -> int:
    result = await session.execute(
        update(Device)
        .where(Device.account_id == account.id, Device.status != "revoked", Device.id != (keep or ""))
        .values(status="revoked", revoked_at=clock.now(), token_hash=None, claim_token_hash=None)
    )
    return result.rowcount


@router.post(
    "/account/password",
    status_code=204,
    operation_id="changePassword",
    responses=signed_in_errors((401, "Wrong current credentials"), (429, "Too many requests")),
)
async def change_password(
    body: PasswordChange,
    request: Request,
    caller: Caller = Depends(current_device),
    session: AsyncSession = Depends(get_db),
) -> Response:
    """Re-wraps the same vault key under a new master password. Every other
    device is signed out unless the user asks to keep them."""
    account = await prove_owner(session, request, caller, body.auth_key, body.totp_code)
    await _set_password(session, account, body.new)
    if not body.keep_other_devices:
        await revoke_others(session, account, keep=caller.device.id)
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="password_changed",
        entity="account",
        entity_id=account.id,
    )
    await session.commit()
    await mail_account(request, session, account, "password_changed")
    return Response(status_code=204)


async def _recovery_account(
    session: AsyncSession, request: Request, body: RecoveryStart, *, completing: bool
) -> Account:
    email = accounts.normalize_email(body.email)
    await limit_attempts(session, request, email)
    account = await _account_by_email(session, email)
    ok = await accounts.verify_key(account.recovery_auth_hash if account else None, body.recovery_auth_key)
    if completing and account is not None and ok:
        verified = account.recovery_auth_hash
        account = await _lock(session, account.id)
        if account is not None and account.recovery_auth_hash != verified:
            ok = await accounts.verify_key(account.recovery_auth_hash, body.recovery_auth_key)
    if account is None or not ok or account.email != email or deletion.is_due(account):
        audit.record(
            session,
            actor=email,
            source="user",
            action="recovery_failed",
            entity="account",
            entity_id=account.id if account else None,
        )
        await session.commit()
        raise await _refusal(session, request, email, ErrorCode.recovery_failed, SIGNIN_FAILURES)
    _key_was_right(request, email)
    await _second_factor(
        session,
        request,
        account,
        body.totp_code,
        ErrorCode.recovery_failed,
        attempts=f"totp:recovery:{account.id}",
        password_was_right=False,
        use=completing,
    )
    if account.disabled_at is not None:
        raise ApiError(403, ErrorCode.account_disabled)
    return account


@router.post(
    "/account/recovery/start",
    response_model=RecoveryWrap,
    operation_id="startRecovery",
    responses=errors((401, "Wrong recovery key"), (403, "The account is disabled"), (429, "Too many requests")),
)
async def recovery_start(
    body: RecoveryStart, request: Request, session: AsyncSession = Depends(get_db)
) -> RecoveryWrap:
    """Proves the recovery key and returns the vault key wrapped by it."""
    account = await _recovery_account(session, request, body, completing=False)
    return RecoveryWrap(
        vault_id=account.vault_id, wrap_rk=Sealed.model_validate_json(account.wrap_rk), erase_at=account.erase_at
    )


@router.post(
    "/account/recovery/complete",
    response_model=SignedIn,
    operation_id="completeRecovery",
    responses=errors(
        (401, "Wrong recovery key"),
        (403, "The account is disabled"),
        (409, "The device belongs to another account"),
        (429, "Too many requests"),
    ),
)
async def recovery_complete(
    body: RecoveryComplete, request: Request, session: AsyncSession = Depends(get_db)
) -> SignedIn:
    """Sets a new master password with the recovery key, signs out every
    device, and signs in this one. Takes the deletion of the account back,
    so whoever learned the password cannot lock its owner out for good."""
    account = await _recovery_account(session, request, body, completing=True)
    # The device it signs in is locked before the others are signed out, and
    # another account's device ends the request at once, so two recoveries
    # never each hold a device the other waits for.
    device = await _lock_device(session, body.device.id)
    if device is not None and device.account_id != account.id:
        raise ApiError(409, ErrorCode.device_revoked)
    await _set_password(session, account, body.new)
    await revoke_others(session, account, keep=device.id if device else None)
    if device is None:
        device = Device(
            id=body.device.id, account_id=account.id, name=body.device.name, status="active", approved_at=clock.now()
        )
        session.add(device)
    else:
        # A claim token it still holds (from before it was revoked) must not
        # replace the token issued here.
        device.status, device.revoked_at, device.name, device.claim_token_hash = (
            "active",
            None,
            body.device.name,
            None,
        )
    token = _issue_token(device)
    audit.record(
        session, actor=account.email, source="user", action="recovery_used", entity="account", entity_id=account.id
    )
    was_scheduled = deletion.is_scheduled(account)
    if was_scheduled:
        deletion.restore(session, account, actor=account.email, source="user")
    await session.commit()
    await mail_account(request, session, account, "recovery_used")
    if was_scheduled:
        await mail_account(request, session, account, "account_restored")
    return await _signed_in(session, account, device, token)
