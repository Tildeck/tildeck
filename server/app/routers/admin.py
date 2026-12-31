"""The admin panel's API (docs/security-model.md, "The admin panel").

Only the panel, served by this same server, calls it, so it stays out of the
client contract (server/openapi.json). Administrators see account metadata
only: no route returns ciphertext, wrapped keys, or hashes.
"""

import hmac
import secrets
from datetime import datetime, timedelta

from fastapi import APIRouter, Cookie, Depends, Header, Query, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app import (
    accounts,
    admin_teams,
    admins,
    audit,
    clock,
    deletion,
    mailer,
    release_check,
    settings_store,
    teams,
    totp_policy,
)
from app.accounts import RateLimiter, client_address
from app.config import get_app_version
from app.db import get_db
from app.models import Account, Admin, AdminSession, AuditEntry, Device, Invite, Record, RelayAgent
from app.protocol import ApiError, ErrorCode
from app.release_check import ReleaseState
from app.routers.account import mail_account, revoke_device
from app.routers.account_changes import set_address
from app.routers.relay import RelayAgentView, agents_of, remove_agent
from app.routers.teams import TeamId

router = APIRouter(prefix="/api/admin", tags=["admin"], include_in_schema=False)

ADDRESS_LIMIT = 30
PASSWORD_LIMIT = 10
CODE_LIMIT = 10
limiter = RateLimiter()

USERNAME_PATTERN = r"^[A-Za-z0-9._@-]{3,100}$"
MIN_PASSWORD = 12


def _limit_address(request: Request) -> None:
    if not limiter.take(f"addr:{client_address(request)}", ADDRESS_LIMIT):
        raise ApiError(429, ErrorCode.rate_limited)


def _set_cookie(response: Response, token: str) -> None:
    # A session cookie: gone with the browser; the server also ends it after
    # 30 idle minutes or 12 hours.
    response.set_cookie(
        admins.SESSION_COOKIE,
        token,
        httponly=True,
        secure=True,
        samesite="strict",
        path="/api/admin",
    )


class SessionView(BaseModel):
    username: str
    csrf_token: str
    time_zone: str


async def _session_view(session: AsyncSession, username: str, csrf_token: str) -> SessionView:
    zone = await settings_store.get_value(session, "time_zone")
    return SessionView(username=username, csrf_token=csrf_token, time_zone=zone)


class Caller:
    def __init__(self, admin: Admin, row: AdminSession) -> None:
        self.admin = admin
        self.session = row

    @property
    def name(self) -> str:
        return self.admin.username


async def current_admin(
    request: Request,
    tildeck_admin: str | None = Cookie(default=None),
    x_csrf_token: str | None = Header(default=None),
    session: AsyncSession = Depends(get_db),
) -> Caller:
    """The signed-in administrator. Every request that changes something also
    carries the session's CSRF token."""
    found = await admins.session_of(session, tildeck_admin)
    if found is None:
        raise ApiError(401, ErrorCode.unauthorized)
    row, admin = found
    if request.method not in ("GET", "HEAD") and not (
        x_csrf_token and hmac.compare_digest(x_csrf_token, row.csrf_token)
    ):
        raise ApiError(403, ErrorCode.csrf_failed)
    await session.commit()
    return Caller(admin, row)


# --- First-run setup ---------------------------------------------------------


class SetupState(BaseModel):
    needed: bool


class SetupStart(BaseModel):
    setup_token: str = Field(max_length=200)
    username: str = Field(pattern=USERNAME_PATTERN)
    password: str = Field(min_length=MIN_PASSWORD, max_length=1000)


class TotpEnrollment(BaseModel):
    secret: str
    uri: str
    qr_image: str


class SetupComplete(BaseModel):
    setup_token: str = Field(max_length=200)
    code: str = Field(max_length=20)


async def _setup_open(session: AsyncSession, request: Request, token: str) -> None:
    _limit_address(request)
    if await admins.admin_count(session) > 0:
        raise ApiError(409, ErrorCode.setup_not_needed)
    if not admins.setup.matches(token):
        raise ApiError(403, ErrorCode.invalid_setup_token)


@router.get("/setup", response_model=SetupState)
async def setup_state(session: AsyncSession = Depends(get_db)) -> SetupState:
    """Whether the server still waits for its first administrator."""
    return SetupState(needed=await admins.admin_count(session) == 0)


@router.post("/setup/start", response_model=TotpEnrollment)
async def setup_start(body: SetupStart, request: Request, session: AsyncSession = Depends(get_db)) -> TotpEnrollment:
    """Checks the setup token and returns a new TOTP secret to enroll. Nothing
    is stored until a code from it is confirmed."""
    await _setup_open(session, request, body.setup_token)
    password_hash = await accounts.hash_key(body.password)
    secret = admins.setup.begin(body.username, password_hash)
    uri = admins.otpauth_uri(secret, body.username)
    return TotpEnrollment(secret=secret, uri=uri, qr_image=admins.qr_image(uri))


@router.post("/setup/complete", response_model=SessionView)
async def setup_complete(
    body: SetupComplete, request: Request, response: Response, session: AsyncSession = Depends(get_db)
) -> SessionView:
    """Creates the first administrator once a code from the new TOTP secret
    is confirmed, and signs them in. An administrator never exists without a
    working second factor."""
    await _setup_open(session, request, body.setup_token)
    pending = admins.setup.pending()
    if pending is None:
        raise ApiError(403, ErrorCode.invalid_setup_token)
    step = admins.totp_step(pending.secret, body.code, None)
    if step is None:
        raise ApiError(401, ErrorCode.invalid_totp)
    admin = admins.new_admin(pending.username, pending.password_hash, pending.secret, step)
    session.add(admin)
    audit.record(
        session, actor=admin.username, source="admin", action="admin_created", entity="admin", entity_id=admin.id
    )
    token, csrf = await admins.open_session(session, admin)
    view = await _session_view(session, admin.username, csrf)
    await session.commit()
    admins.setup.close()
    _set_cookie(response, token)
    return view


# --- Sessions ----------------------------------------------------------------


class SignIn(BaseModel):
    username: str = Field(max_length=100)
    password: str = Field(max_length=1000)
    code: str = Field(max_length=20)


@router.post("/session", response_model=SessionView)
async def sign_in(
    body: SignIn, request: Request, response: Response, session: AsyncSession = Depends(get_db)
) -> SessionView:
    """Password and TOTP code. Failures look the same whichever part was
    wrong, and are logged."""
    _limit_address(request)
    password_attempts = f"admin:{body.username.lower()}|{client_address(request)}"
    if not limiter.take(password_attempts, PASSWORD_LIMIT):
        raise ApiError(429, ErrorCode.rate_limited)
    # Locked until this attempt commits: two sign-ins with the same code
    # cannot both read the old last step and both pass.
    admin = await session.scalar(select(Admin).where(Admin.username == body.username).with_for_update())
    usable = admin if admin is not None and admin.disabled_at is None else None
    # Verified even without a usable administrator, so the time taken does
    # not tell which usernames exist.
    ok = await accounts.verify_key(usable.password_hash if usable else None, body.password)
    step = None
    if ok and admin:
        code_attempts = f"admin-totp:{admin.id}"
        if limiter.take(code_attempts, CODE_LIMIT):
            step = admins.totp_step(admins.secret_of(admin), body.code, admin.totp_last_step)
        if step is not None:
            limiter.give_back(code_attempts)
            limiter.give_back(password_attempts)
    if admin is None or step is None:
        audit.record(
            session,
            actor=body.username[:100],
            source="admin",
            action="admin_signin_failed",
            entity="admin",
            entity_id=admin.id if admin else None,
        )
        await session.commit()
        raise ApiError(401, ErrorCode.invalid_credentials)
    admin.totp_last_step = step
    token, csrf = await admins.open_session(session, admin)
    audit.record(
        session, actor=admin.username, source="admin", action="admin_signin", entity="admin", entity_id=admin.id
    )
    view = await _session_view(session, admin.username, csrf)
    await session.commit()
    _set_cookie(response, token)
    return view


@router.get("/session", response_model=SessionView)
async def get_session(caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)) -> SessionView:
    return await _session_view(session, caller.name, caller.session.csrf_token)


@router.delete("/session", status_code=204)
async def sign_out(
    tildeck_admin: str | None = Cookie(default=None),
    caller: Caller = Depends(current_admin),
    session: AsyncSession = Depends(get_db),
) -> Response:
    await admins.close_session(session, tildeck_admin)
    await session.commit()
    response = Response(status_code=204)
    response.delete_cookie(admins.SESSION_COOKIE, path="/api/admin", secure=True, httponly=True, samesite="strict")
    return response


# --- Users and devices -------------------------------------------------------


class DeviceRow(BaseModel):
    id: str
    name: str
    status: str
    created_at: datetime
    last_seen_at: datetime | None


class UserRow(BaseModel):
    id: str
    email: str
    email_verified: bool
    disabled: bool
    erase_at: datetime | None
    created_at: datetime
    last_seen_at: datetime | None
    devices: int
    records: int
    storage_bytes: int


class UserDetail(UserRow):
    locale: str
    totp_enabled: bool
    device_list: list[DeviceRow]
    relay_agents: list[RelayAgentView]
    teams_on: bool
    teams: list[admin_teams.UserTeam]


async def _accounts_and_rows(session: AsyncSession, account_id: str | None = None) -> list[tuple[Account, UserRow]]:
    devices = (
        select(
            Device.account_id,
            func.count().filter(Device.status != "revoked").label("devices"),
            func.max(Device.last_seen_at).label("last_seen"),
        )
        .group_by(Device.account_id)
        .subquery()
    )
    records = (
        select(
            Record.account_id,
            func.count().filter(Record.deleted.is_(False)).label("records"),
            func.coalesce(func.sum(func.octet_length(Record.ct)), 0).label("storage"),
        )
        .group_by(Record.account_id)
        .subquery()
    )
    query = (
        select(Account, devices.c.devices, devices.c.last_seen, records.c.records, records.c.storage)
        .outerjoin(devices, devices.c.account_id == Account.id)
        .outerjoin(records, records.c.account_id == Account.id)
        .order_by(Account.created_at.desc())
    )
    if account_id is not None:
        query = query.where(Account.id == account_id)
    return [
        (
            account,
            UserRow(
                id=account.id,
                email=account.email,
                email_verified=account.email_verified_at is not None,
                disabled=account.disabled_at is not None,
                erase_at=account.erase_at,
                created_at=account.created_at,
                last_seen_at=last_seen,
                devices=device_count or 0,
                records=record_count or 0,
                storage_bytes=int(storage or 0),
            ),
        )
        for account, device_count, last_seen, record_count, storage in (await session.execute(query)).all()
    ]


async def _account(session: AsyncSession, account_id: str, *, lock: bool = False, delete: bool = False) -> Account:
    """The account. A change locks it (until the transaction ends) and reads
    it again, so it decides from the current state: two at once act once,
    and one that waited on a delete finds nothing. A delete takes the
    stronger lock, which inserts referencing the account also wait for."""
    query = select(Account).where(Account.id == account_id)
    if lock or delete:
        query = query.with_for_update(key_share=not delete).execution_options(populate_existing=True)
    account = await session.scalar(query)
    if account is None:
        raise ApiError(404, ErrorCode.not_found)
    return account


@router.get("/users", response_model=list[UserRow])
async def list_users(caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)) -> list[UserRow]:
    return [row for _, row in await _accounts_and_rows(session)]


@router.get("/users/{account_id}", response_model=UserDetail)
async def get_user(
    account_id: str, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> UserDetail:
    found = await _accounts_and_rows(session, account_id)
    if not found:
        raise ApiError(404, ErrorCode.not_found)
    [(account, row)] = found
    device_list = (
        await session.scalars(select(Device).where(Device.account_id == account.id).order_by(Device.created_at))
    ).all()
    return UserDetail(
        **row.model_dump(),
        locale=account.locale,
        totp_enabled=account.totp_secret_encrypted is not None,
        device_list=[
            DeviceRow(id=d.id, name=d.name, status=d.status, created_at=d.created_at, last_seen_at=d.last_seen_at)
            for d in device_list
        ],
        relay_agents=await agents_of(session, account.id),
        teams_on=await teams.is_on(session),
        teams=await admin_teams.teams_of(session, account.id),
    )


async def _set_disabled(session: AsyncSession, caller: Caller, account_id: str, disabled: bool) -> Response:
    account = await _account(session, account_id, lock=True)
    if (account.disabled_at is not None) != disabled:
        account.disabled_at = clock.now() if disabled else None
        audit.record(
            session,
            actor=caller.name,
            source="admin",
            action="account_disabled" if disabled else "account_enabled",
            entity="account",
            entity_id=account.id,
            new_value=account.email,
        )
        await session.commit()
    return Response(status_code=204)


@router.post("/users/{account_id}/disable", status_code=204)
async def disable_user(
    account_id: str, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    """The account's devices stop syncing at once; nothing is deleted."""
    return await _set_disabled(session, caller, account_id, True)


@router.post("/users/{account_id}/enable", status_code=204)
async def enable_user(
    account_id: str, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    return await _set_disabled(session, caller, account_id, False)


@router.post("/users/{account_id}/totp/disable", status_code=204)
async def disable_user_totp(
    account_id: str, request: Request, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    """For a user who lost the authenticator: two-factor sign-in goes off,
    the activity log records who did it, and the user is told by email."""
    account = await _account(session, account_id, lock=True)
    if account.totp_secret_encrypted is None and account.totp_pending_encrypted is None:
        return Response(status_code=204)
    account.totp_secret_encrypted = account.totp_pending_encrypted = account.totp_last_step = None
    audit.record(
        session,
        actor=caller.name,
        source="admin",
        action="totp_reset",
        entity="account",
        entity_id=account.id,
        new_value=account.email,
    )
    await session.commit()
    await mail_account(request, session, account, "totp_reset")
    return Response(status_code=204)


@router.delete("/users/{account_id}", status_code=204)
async def delete_user(
    account_id: str, request: Request, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    """Deletes the account with its devices and records. The vaults on the
    user's devices stay, locked with the master password."""
    account = await _account(session, account_id, delete=True)
    await deletion.erase(
        session,
        request.app.state.mailer,
        account,
        actor=caller.name,
        source="admin",
        tell_owner=deletion.is_scheduled(account),
    )
    return Response(status_code=204)


@router.post("/users/{account_id}/restore", status_code=204)
async def restore_user(
    account_id: str, request: Request, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    account = await _account(session, account_id, lock=True)
    if deletion.is_due(account):
        raise ApiError(404, ErrorCode.not_found)
    if deletion.is_scheduled(account):
        deletion.restore(session, account, actor=caller.name, source="admin")
        await session.commit()
        restored = "account_restored" if account.disabled_at is None else "account_restored_disabled"
        await mail_account(request, session, account, restored)
    return Response(status_code=204)


class AddressChange(BaseModel):
    email: str = Field(max_length=320)


@router.put("/users/{account_id}/email", status_code=204)
async def change_user_email(
    account_id: str,
    body: AddressChange,
    request: Request,
    caller: Caller = Depends(current_admin),
    session: AsyncSession = Depends(get_db),
) -> Response:
    email = accounts.normalize_email(body.email)
    if not accounts.is_email(email):
        raise ApiError(422, ErrorCode.invalid_email)
    account = await _account(session, account_id, delete=True)
    old, locale = account.email, account.locale
    if email == old:
        return Response(status_code=204)
    await set_address(session, account, email, actor=caller.name, source="admin")
    for address in (old, email):
        await mailer.notify(
            request.app.state.mailer, session, to=address, locale=locale, kind="email_changed", email=email
        )
    return Response(status_code=204)


@router.post("/devices/{device_id}/revoke", status_code=204)
async def revoke(
    device_id: str, request: Request, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    device = await session.get(Device, device_id)
    if device is None:
        raise ApiError(404, ErrorCode.not_found)
    account = await _account(session, device.account_id)
    await revoke_device(request, session, account, device, actor=caller.name, source="admin")
    return Response(status_code=204)


@router.delete("/relay-agents/{agent_id}", status_code=204)
async def remove_relay_agent(
    agent_id: str, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    agent = await session.get(RelayAgent, agent_id)
    if agent is None:
        raise ApiError(404, ErrorCode.not_found)
    await remove_agent(session, agent, actor=caller.name, source="admin")
    return Response(status_code=204)


@router.get("/teams", response_model=admin_teams.TeamList)
async def list_teams(
    caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> admin_teams.TeamList:
    return await admin_teams.every_team(session)


@router.get("/teams/{team_id}", response_model=admin_teams.TeamDetail)
async def get_team(
    team_id: TeamId, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> admin_teams.TeamDetail:
    return await admin_teams.one_team(session, team_id)


@router.post("/teams/{team_id}/members/{account_id}/cut-off", status_code=204)
async def cut_off_member(
    team_id: TeamId,
    account_id: str,
    caller: Caller = Depends(current_admin),
    session: AsyncSession = Depends(get_db),
) -> Response:
    await admin_teams.set_cut_off(session, team_id, account_id, cut_off=True, actor=caller.name)
    return Response(status_code=204)


@router.post("/teams/{team_id}/members/{account_id}/take-back", status_code=204)
async def take_back_cut_off(
    team_id: TeamId,
    account_id: str,
    caller: Caller = Depends(current_admin),
    session: AsyncSession = Depends(get_db),
) -> Response:
    await admin_teams.set_cut_off(session, team_id, account_id, cut_off=False, actor=caller.name)
    return Response(status_code=204)


# --- Settings ----------------------------------------------------------------


class SettingRow(BaseModel):
    key: str
    secret: bool
    kind: str
    choices: list[str] | None
    locked: bool
    origin: str
    configured: bool
    description: str
    value: str | None = None


class SettingsChange(BaseModel):
    values: dict[str, str] = Field(max_length=50)


@router.get("/settings", response_model=list[SettingRow])
async def list_settings(
    caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> list[SettingRow]:
    """Every setting and where its value comes from. Secret values never
    leave the server; the row says only whether one is set."""
    return [SettingRow(**row) for row in await settings_store.describe_all(session)]


@router.put("/settings", status_code=204)
async def change_settings(
    body: SettingsChange, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    """Saves every changed setting of the page together: all of them or none.
    A refusal names the setting it is about, so the panel shows it under
    that field."""
    refusals = {
        settings_store.UnknownSetting: (404, ErrorCode.not_found),
        settings_store.SettingLocked: (409, ErrorCode.setting_locked),
        settings_store.InvalidSettingValue: (422, ErrorCode.invalid_request),
    }
    smtp_before = await settings_store.smtp_settings(session)
    for key, value in body.values.items():
        try:
            if len(value) > 2000:
                raise settings_store.InvalidSettingValue(key)
            await settings_store.set_value(session, key, value, actor=caller.name, source="admin")
        except tuple(refusals) as e:
            await session.rollback()
            status, code = refusals[type(e)]
            return JSONResponse({"error": code.value, "key": key}, status_code=status)
    smtp_now = await settings_store.smtp_settings(session)
    if "smtp_password" not in body.values and settings_store.smtp_password_must_be_sent_again(smtp_before, smtp_now):
        await session.rollback()
        return JSONResponse({"error": ErrorCode.smtp_password_required.value, "key": "smtp_password"}, status_code=422)
    await totp_policy.note_when_required(session)
    await session.commit()
    return Response(status_code=204)


class ServerHealth(BaseModel):
    email_missing: list[str]
    email_password_withheld: bool
    public_url: str | None
    public_url_https: bool
    version: str
    release: ReleaseState


@router.get("/health", response_model=ServerHealth)
async def server_health(
    caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> ServerHealth:
    public_url = await settings_store.get_value(session, "public_url") or None
    asks = await settings_store.get_value(session, "update_check") == "on"
    email_missing = await mailer.missing_settings(session)
    smtp = await settings_store.smtp_settings(session)
    await session.commit()
    return ServerHealth(
        email_missing=email_missing,
        email_password_withheld="smtp_password" in email_missing and smtp.environment_password_withheld,
        public_url=public_url,
        public_url_https=public_url is not None and public_url.lower().startswith("https://"),
        version=get_app_version(),
        release=await release_check.releases.state() if asks else ReleaseState(state="off"),
    )


# --- Invitations -------------------------------------------------------------

INVITE_TTL = timedelta(days=7)


class InviteCreate(BaseModel):
    email: str = Field(max_length=320)
    locale: str = Field(default="en", pattern="^(en|he)$")


class InviteCreated(BaseModel):
    id: str
    email: str
    code: str
    expires_at: datetime
    emailed: bool


class InviteRow(BaseModel):
    id: str
    email: str
    created_by: str
    created_at: datetime
    expires_at: datetime
    status: str


def _invite_status(invite: Invite) -> str:
    if invite.used_at is not None:
        return "used"
    if invite.revoked_at is not None:
        return "revoked"
    if invite.expires_at <= clock.now():
        return "expired"
    return "open"


@router.post("/invites", response_model=InviteCreated, status_code=201)
async def create_invite(
    body: InviteCreate,
    request: Request,
    caller: Caller = Depends(current_admin),
    session: AsyncSession = Depends(get_db),
) -> InviteCreated:
    """An invitation for one address. The code is shown here once and, with
    email configured, sent to the address; the server keeps only its hash."""
    email = accounts.normalize_email(body.email)
    if not accounts.is_email(email):
        raise ApiError(422, ErrorCode.invalid_email)
    if await session.scalar(select(Account).where(Account.email == email)) is not None:
        raise ApiError(409, ErrorCode.email_taken)
    code = secrets.token_urlsafe(12)
    invite = Invite(
        id=accounts.new_id(),
        code_hash=accounts.token_hash(code),
        email=email,
        created_by=caller.name,
        expires_at=clock.now() + INVITE_TTL,
    )
    session.add(invite)
    audit.record(
        session,
        actor=caller.name,
        source="admin",
        action="invite_created",
        entity="invite",
        entity_id=invite.id,
        new_value=email,
    )
    await session.commit()
    emailed = await mailer.notify(
        request.app.state.mailer,
        session,
        to=email,
        locale=body.locale,
        kind="invite",
        email=email,
        code=code,
        expires=invite.expires_at,
        link=mailer.DOWNLOAD_PAGE,
    )
    return InviteCreated(id=invite.id, email=email, code=code, expires_at=invite.expires_at, emailed=emailed)


@router.get("/invites", response_model=list[InviteRow])
async def list_invites(
    caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> list[InviteRow]:
    rows = (await session.scalars(select(Invite).order_by(Invite.created_at.desc()))).all()
    return [
        InviteRow(
            id=i.id,
            email=i.email,
            created_by=i.created_by,
            created_at=i.created_at,
            expires_at=i.expires_at,
            status=_invite_status(i),
        )
        for i in rows
    ]


@router.post("/invites/{invite_id}/revoke", status_code=204)
async def revoke_invite(
    invite_id: str, caller: Caller = Depends(current_admin), session: AsyncSession = Depends(get_db)
) -> Response:
    invite = await session.get(Invite, invite_id)
    if invite is None:
        raise ApiError(404, ErrorCode.not_found)
    if invite.used_at is None and invite.revoked_at is None:
        invite.revoked_at = clock.now()
        audit.record(
            session,
            actor=caller.name,
            source="admin",
            action="invite_revoked",
            entity="invite",
            entity_id=invite.id,
            old_value=invite.email,
        )
        await session.commit()
    return Response(status_code=204)


# --- Activity log ------------------------------------------------------------


class ActivityRow(BaseModel):
    id: int
    at: datetime
    actor: str
    source: str
    action: str
    entity: str
    entity_id: str | None
    old_value: str | None
    new_value: str | None


class ActivityPage(BaseModel):
    entries: list[ActivityRow]
    more: bool


@router.get("/activity", response_model=ActivityPage)
async def activity(
    before: int | None = Query(default=None, ge=1),
    limit: int = Query(default=50, ge=1, le=200),
    caller: Caller = Depends(current_admin),
    session: AsyncSession = Depends(get_db),
) -> ActivityPage:
    """Newest first; page with the id of the last entry seen. Secret values
    were redacted when they were written."""
    query = select(AuditEntry).order_by(AuditEntry.id.desc()).limit(limit + 1)
    if before is not None:
        query = query.where(AuditEntry.id < before)
    rows = (await session.scalars(query)).all()
    return ActivityPage(
        entries=[
            ActivityRow(
                id=r.id,
                at=r.at,
                actor=r.actor,
                source=r.source,
                action=r.action,
                entity=r.entity,
                entity_id=r.entity_id,
                old_value=r.old_value,
                new_value=r.new_value,
            )
            for r in rows[:limit]
        ],
        more=len(rows) > limit,
    )
