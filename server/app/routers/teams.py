import base64
from datetime import datetime, timedelta
from typing import Annotated, Literal

from fastapi import APIRouter, BackgroundTasks, Depends, Path, Query, Request, Response
from pydantic import AfterValidator, BaseModel, Field
from sqlalchemy import delete, func, or_, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app import accounts, audit, clock, team_log, teams
from app.db import async_session, get_db
from app.mailer import Mailer, notify
from app.models import (
    Account,
    MemberKeys,
    SharedVault,
    SharedVaultKey,
    SharedVaultNotice,
    Team,
    TeamEvent,
    TeamInvitation,
    TeamMember,
)
from app.protocol import ApiError, ErrorCode, require_protocol
from app.routers.account import Caller, current_device, locked_account, refuse_unverified, signed_in_errors
from app.team_log import (
    MOST_MEMBERS,
    AddMember,
    AddOwner,
    CreateVault,
    DeleteTeam,
    DeleteVault,
    EventRefused,
    RemoveMember,
    RemoveOwner,
    RenameTeam,
    SetVault,
    thirty_two_bytes,
)

router = APIRouter(prefix="/api/teams", tags=["teams"], dependencies=[Depends(require_protocol)])

TEAMS_CREATED_PER_ACCOUNT = 10
INVITATIONS_PER_DAY = 50
INVITATION_DAYS = timedelta(days=7)
EVENTS_PER_ANSWER = 1000
EVENT_CHARACTERS = 64 * 1024

ACCOUNT_CANNOT_USE_TEAMS = (
    403,
    "The email address is not confirmed, the account is disabled, is being deleted, or has to turn two-factor sign-in"
    " on first, this server does not allow teams, or the member's role does not allow this",
)
NO_SUCH_TEAM = (404, "The account has no such team")


def _public_key(value: str) -> str:
    thirty_two_bytes(value)
    return value


def base64_of(length: int):
    def check(value: str) -> str:
        if len(base64.b64decode(value, validate=True)) != length:
            raise ValueError(f"must decode to {length} bytes")
        return value

    return AfterValidator(check)


def _is_base64(value: str) -> str:
    base64.b64decode(value, validate=True)
    return value


PublicKey = Annotated[str, AfterValidator(_public_key)]
Signature = Annotated[str, base64_of(64)]
SealedKey = Annotated[str, base64_of(80)]
AccountId = Annotated[str, Field(max_length=36)]


def _team_id(in_path: str) -> str:
    return in_path.replace("-", "+").replace("_", "/") + "="


def id_in_path(team_id: str) -> str:
    return team_id.replace("+", "-").replace("/", "_").rstrip("=")


TeamId = Annotated[
    str,
    Path(pattern=r"^[A-Za-z0-9_-]{43}$", description="The team's id in base64url without padding"),
    AfterValidator(_team_id),
]


class NewMemberKeys(BaseModel):
    signing_key: PublicKey
    receiving_key: PublicKey


class MemberKeysView(BaseModel):
    account_id: str
    signing_key: str
    receiving_key: str


class SignedEvent(BaseModel):
    event: str = Field(max_length=EVENT_CHARACTERS, description="The exact bytes that were signed, in base64")
    signature: str = Field(max_length=88)


class NewEvent(BaseModel):
    event: Annotated[str, Field(max_length=EVENT_CHARACTERS), AfterValidator(_is_base64)]
    signature: Signature
    sealed_keys: dict[AccountId, SealedKey] = Field(
        default_factory=dict,
        max_length=MOST_MEMBERS,
        description="With an event that creates or sets a shared vault: its key, sealed to everyone it newly names",
    )

    def raw(self) -> tuple[bytes, bytes]:
        return base64.b64decode(self.event), base64.b64decode(self.signature)


class SharedVaultCursor(BaseModel):
    vault_id: str
    generation: int
    revision: int
    sealed_key: str


class TeamPerson(BaseModel):
    account_id: str
    email: str | None = Field(description="Absent when the account was deleted")
    state: Literal["active", "disabled", "deleted", "left"] = Field(
        description="An account that an administrator cut off from the team is also given as left"
    )


class AccessNotice(BaseModel):
    vault_id: str
    account_id: str
    given_by: str
    stays_as_reader: bool


class TeamSummary(BaseModel):
    team_id: str
    number: int = Field(description="The number of the newest event the account may read")
    head: str = Field(description="The hash of that event")
    vaults: list[SharedVaultCursor]
    people: list[TeamPerson]
    notices: list[AccessNotice] = Field(description="Access that ends once someone gives the vault a new key")


class Inviter(BaseModel):
    account_id: str
    email: str
    signing_key: str
    receiving_key: str


class ReceivedInvitation(BaseModel):
    id: str
    team_id: str
    team_name: str
    invited_by: Inviter
    expires_at: datetime
    accepted: bool


class SentInvitation(BaseModel):
    id: str
    team_id: str
    email: str
    expires_at: datetime
    accepted_by: MemberKeysView | None


class TeamsOverview(BaseModel):
    restore_number: str = Field(description="Changes when the server was restored from a backup")
    teams: list[TeamSummary]
    received: list[ReceivedInvitation]
    sent: list[SentInvitation]


class TeamPage(BaseModel):
    number: int
    events: list[SignedEvent]


class NewInvitation(BaseModel):
    email: str = Field(max_length=320)


def _member_keys_view(keys: MemberKeys) -> MemberKeysView:
    return MemberKeysView(account_id=keys.account_id, signing_key=keys.signing_key, receiving_key=keys.receiving_key)


async def team_caller(caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)) -> Caller:
    refuse_unverified(caller)
    await teams.refuse_when_off(session)
    return caller


@router.put(
    "/keys",
    response_model=MemberKeysView,
    operation_id="publishMemberKeys",
    summary="Publish the account's public keys",
    description="Stores the keys when the account has none. It never replaces them: the answer always holds the stored"
    " keys, and the app compares them with its own.",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_TEAMS),
)
async def publish_member_keys(
    body: NewMemberKeys, caller: Caller = Depends(team_caller), session: AsyncSession = Depends(get_db)
) -> MemberKeysView:
    account = await locked_account(session, caller)
    keys = await session.get(MemberKeys, account.id)
    if keys is None:
        keys = MemberKeys(account_id=account.id, signing_key=body.signing_key, receiving_key=body.receiving_key)
        session.add(keys)
    published = _member_keys_view(keys)
    await session.commit()
    return published


@router.get(
    "",
    response_model=TeamsOverview,
    operation_id="teamsOverview",
    summary="What changed in the account's teams, and its invitations",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_TEAMS),
)
async def overview(caller: Caller = Depends(team_caller), session: AsyncSession = Depends(get_db)) -> TeamsOverview:
    account = caller.account
    team_ids = await session.scalars(
        select(TeamMember.team_id).where(TeamMember.account_id == account.id, teams.IS_IN_TEAM)
    )
    summaries = [await _summary(session, account.id, team_id) for team_id in team_ids.all()]
    answer = TeamsOverview(
        restore_number=await teams.restore_number(session),
        teams=[summary for summary in summaries if summary is not None],
        received=await _received(session, account),
        sent=await _sent(session, account),
    )
    await session.commit()
    return answer


async def _summary(session: AsyncSession, account_id: str, team_id: str) -> TeamSummary | None:
    team = await teams.locked_team(session, team_id, to_change=False)
    member = await teams.served_member(session, team_id, account_id)
    if member is None:
        return None
    if member.removed_by_event is not None:
        last = await session.get(TeamEvent, (team_id, member.removed_by_event))
        return TeamSummary(
            team_id=team_id,
            number=last.number,
            head=team_log.text_of(team_log.digest(last.event)),
            vaults=[],
            people=[],
            notices=[],
        )
    rows = await session.execute(
        select(SharedVault, SharedVaultKey.sealed_key)
        .join(SharedVaultKey, SharedVaultKey.vault_id == SharedVault.id)
        .where(SharedVault.team_id == team_id, SharedVaultKey.account_id == account_id)
        .order_by(SharedVault.id)
    )
    return TeamSummary(
        team_id=team_id,
        number=team.number,
        head=team_log.text_of(team.head),
        vaults=[
            SharedVaultCursor(
                vault_id=vault.id,
                generation=team.vaults[vault.id].generation,
                revision=vault.revision,
                sealed_key=sealed_key,
            )
            for vault, sealed_key in rows
            if vault.id in team.vaults
        ],
        people=await _people(session, team_id, team),
        notices=await _notices(session, team_id, team),
    )


def _open_invitations():
    return (
        select(TeamInvitation)
        .where(
            TeamInvitation.closed_at.is_(None),
            or_(TeamInvitation.accepted_by.is_not(None), TeamInvitation.expires_at > clock.now()),
        )
        .order_by(TeamInvitation.created_at)
    )


async def _received(session: AsyncSession, account: Account) -> list[ReceivedInvitation]:
    rows = await session.scalars(
        _open_invitations().where(
            or_(
                TeamInvitation.accepted_by == account.id,
                (TeamInvitation.email == account.email) & TeamInvitation.accepted_by.is_(None),
            )
        )
    )
    received = []
    for invitation in rows.all():
        team = await teams.replayed(session, invitation.team_id)
        inviter = await session.get(Account, invitation.invited_by)
        keys = await session.get(MemberKeys, invitation.invited_by)
        if keys is None or not teams.is_served(inviter) or not teams.may_invite(team, inviter.id):
            continue
        received.append(
            ReceivedInvitation(
                id=invitation.id,
                team_id=invitation.team_id,
                team_name=team.name,
                invited_by=Inviter(email=inviter.email, **_member_keys_view(keys).model_dump()),
                expires_at=invitation.expires_at,
                accepted=invitation.accepted_by is not None,
            )
        )
    return received


async def _sent(session: AsyncSession, account: Account) -> list[SentInvitation]:
    rows = await session.scalars(_open_invitations().where(TeamInvitation.invited_by == account.id))
    return [await _sent_view(session, invitation) for invitation in rows.all()]


async def _sent_view(session: AsyncSession, invitation: TeamInvitation) -> SentInvitation:
    keys = await session.get(MemberKeys, invitation.accepted_by) if invitation.accepted_by else None
    return SentInvitation(
        id=invitation.id,
        team_id=invitation.team_id,
        email=invitation.email,
        expires_at=invitation.expires_at,
        accepted_by=_member_keys_view(keys) if keys else None,
    )


@router.get(
    "/{team_id}",
    response_model=TeamPage,
    operation_id="readTeam",
    summary="The signed events of a team after one that the device has",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_TEAMS, NO_SUCH_TEAM),
)
async def read_team(
    team_id: TeamId,
    after: int = Query(default=0, ge=0),
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> TeamPage:
    team = await teams.locked_team(session, team_id, to_change=False)
    member = await teams.membership(session, team_id, caller.account.id)
    number = member.removed_by_event or team.number
    events = await session.scalars(
        select(TeamEvent)
        .where(TeamEvent.team_id == team_id, TeamEvent.number > after, TeamEvent.number <= number)
        .order_by(TeamEvent.number)
        .limit(EVENTS_PER_ANSWER)
    )
    return TeamPage(
        number=number,
        events=[
            SignedEvent(event=team_log.text_of(row.event), signature=team_log.text_of(row.signature)) for row in events
        ],
    )


async def _people(session: AsyncSession, team_id: str, team: team_log.Team) -> list[TeamPerson]:
    accounts_by_id = await teams.people(session, list(team.members))
    left = set(
        await session.scalars(select(TeamMember.account_id).where(TeamMember.team_id == team_id, ~teams.IS_IN_TEAM))
    )

    def state(id: str, account: Account | None) -> str:
        if account is None or account.erase_at is not None:
            return "deleted"
        if id in left:
            return "left"
        return "disabled" if account.disabled_at is not None else "active"

    return [
        TeamPerson(account_id=id, email=account.email if account else None, state=state(id, account))
        for id in sorted(team.members)
        for account in [accounts_by_id.get(id)]
    ]


async def _notices(session: AsyncSession, team_id: str, team: team_log.Team) -> list[AccessNotice]:
    rows = await session.scalars(
        select(SharedVaultNotice)
        .join(SharedVault, SharedVault.id == SharedVaultNotice.vault_id)
        .where(SharedVault.team_id == team_id)
        .order_by(SharedVaultNotice.vault_id, SharedVaultNotice.account_id, SharedVaultNotice.given_by)
    )
    return [
        AccessNotice(
            vault_id=row.vault_id, account_id=row.account_id, given_by=row.given_by, stays_as_reader=row.stays_as_reader
        )
        for row in rows
        if row.account_id not in team.owners
    ]


@router.post(
    "",
    status_code=204,
    operation_id="createTeam",
    summary="Create a team with its first event",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_USE_TEAMS,
        (409, "The account created the most teams it can have"),
        (422, "The event does not follow the rules, or holds other keys than the published ones"),
    ),
)
async def create_team(
    body: NewEvent, caller: Caller = Depends(team_caller), session: AsyncSession = Depends(get_db)
) -> Response:
    account = await locked_account(session, caller)
    event, signature = body.raw()
    try:
        team = team_log.start(event, signature)
    except EventRefused:
        raise ApiError(422, ErrorCode.team_event_refused) from None
    team_id = team_log.text_of(team.id)
    if set(team.members) != {account.id}:
        raise ApiError(422, ErrorCode.team_event_refused)
    if await session.get(Team, team_id) is not None:
        return Response(status_code=204)
    await _refuse_other_keys(session, account.id, team.members[account.id])
    created = await session.scalar(
        select(func.count()).select_from(Team).where(Team.created_by == account.id, Team.deleted_at.is_(None))
    )
    if created >= TEAMS_CREATED_PER_ACCOUNT:
        raise ApiError(409, ErrorCode.team_limit_reached)
    session.add(Team(id=team_id, created_by=account.id, created_at=clock.now()))
    await session.flush()
    session.add(TeamEvent(team_id=team_id, number=1, event=event, signature=signature))
    session.add(TeamMember(team_id=team_id, account_id=account.id, joined_at=clock.now()))
    _record(session, account, team_id, "team_created", new_value=team.name)
    await session.commit()
    return Response(status_code=204)


async def _refuse_other_keys(session: AsyncSession, account_id: str, keys: team_log.PublicKeys) -> None:
    published = await session.get(MemberKeys, account_id)
    if published is None:
        raise ApiError(409, ErrorCode.member_keys_missing)
    if (published.signing_key, published.receiving_key) != (
        team_log.text_of(keys.signing),
        team_log.text_of(keys.receiving),
    ):
        raise ApiError(422, ErrorCode.team_event_refused)


def _record(
    session: AsyncSession,
    account: Account,
    team_id: str,
    action: str,
    *,
    old_value: str | None = None,
    new_value: str | None = None,
) -> None:
    audit.record(
        session,
        actor=account.email,
        source="user",
        action=action,
        entity="team",
        entity_id=team_id,
        old_value=old_value,
        new_value=new_value,
    )


@router.post(
    "/{team_id}/events",
    status_code=204,
    operation_id="changeTeam",
    summary="Add the next signed event to a team",
    description="An event that is already in the list is accepted again, so a request whose answer was lost can be sent"
    " once more.",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_USE_TEAMS,
        NO_SUCH_TEAM,
        (409, "Another event came first, or the last owner cannot stop being one"),
        (422, "The event does not follow the rules, or misses a sealed key"),
    ),
)
async def change_team(
    team_id: TeamId,
    body: NewEvent,
    request: Request,
    background: BackgroundTasks,
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> Response:
    account = await locked_account(session, caller)
    proposed = await propose(session, team_id, account, body)
    if proposed is None:
        return Response(status_code=204)
    document, before, after = proposed
    tell = await _carry_out(session, account, team_id, document.change, before, after, body.sealed_keys)
    await session.commit()
    if tell is not None:
        background.add_task(_tell, request.app.state.mailer, *tell, team=after.name, by=account.email)
    return Response(status_code=204)


async def propose(
    session: AsyncSession, team_id: str, account: Account, body: NewEvent
) -> tuple[team_log.LaterEvent, team_log.Team, team_log.Team] | None:
    before = await teams.locked_team(session, team_id, to_change=True)
    member = await teams.membership(session, team_id, account.id)
    event, signature = body.raw()
    try:
        document = team_log.decode(event)
    except EventRefused:
        raise ApiError(422, ErrorCode.team_event_refused) from None
    if document.account != account.id:
        raise ApiError(422, ErrorCode.team_event_refused)
    if document.number <= before.number:
        stored = await session.get(TeamEvent, (team_id, document.number))
        if stored.event == event:
            return None
    if member.removed_by_event is not None:
        raise ApiError(404, ErrorCode.team_not_found)
    if document.number != before.number + 1 or document.previous != before.head:
        raise ApiError(409, ErrorCode.team_changed)
    try:
        after = team_log.follow(before, event, signature)
    except EventRefused:
        raise ApiError(422, ErrorCode.team_event_refused) from None
    session.add(TeamEvent(team_id=team_id, number=after.number, event=event, signature=signature))
    return document, before, after


async def _carry_out(
    session: AsyncSession,
    author: Account,
    team_id: str,
    change: team_log.LaterChange,
    before: team_log.Team,
    after: team_log.Team,
    sealed_keys: dict[str, str],
) -> tuple[str, str] | None:
    if not isinstance(change, CreateVault | SetVault) and sealed_keys:
        raise ApiError(422, ErrorCode.team_event_refused)
    match change:
        case RenameTeam():
            _record(session, author, team_id, "team_renamed", old_value=before.name, new_value=after.name)
        case DeleteTeam():
            await session.execute(update(Team).where(Team.id == team_id).values(deleted_at=clock.now()))
            await session.execute(delete(SharedVault).where(SharedVault.team_id == team_id))
            await close_invitations(session, TeamInvitation.team_id == team_id)
            _record(session, author, team_id, "team_deleted", old_value=before.name)
        case AddMember():
            await _admit(session, author, team_id, change)
            _record(session, author, team_id, "team_member_added", new_value=await _name(session, change.account))
            return "team_added", change.account
        case RemoveMember():
            await session.execute(
                update(TeamMember)
                .where(TeamMember.team_id == team_id, TeamMember.account_id == change.account)
                .values(removed_by_event=after.number, cut_off_at=None)
            )
            await close_invitations(
                session, TeamInvitation.team_id == team_id, TeamInvitation.invited_by == change.account
            )
            _record(session, author, team_id, "team_member_removed", old_value=await _name(session, change.account))
            return "team_removed", change.account
        case AddOwner():
            _record(session, author, team_id, "team_owner_added", new_value=await _name(session, change.account))
        case RemoveOwner():
            owners = await _people(session, team_id, after)
            if not any(owner.state == "active" for owner in owners if owner.account_id in after.owners):
                raise ApiError(409, ErrorCode.team_last_owner)
            _record(session, author, team_id, "team_owner_removed", old_value=await _name(session, change.account))
        case CreateVault():
            if await session.get(SharedVault, change.vault) is not None:
                raise ApiError(422, ErrorCode.team_event_refused)
            session.add(SharedVault(id=change.vault, team_id=team_id, revision=0))
            await session.flush()
            store_keys(session, change.vault, sealed_keys, needed=change.access.keys())
            await record_access(session, author, team_id, "shared_vault_created", change.vault, {}, change.access)
        case SetVault():
            old = before.vaults[change.vault]
            if change.generation != old.generation:
                raise ApiError(422, ErrorCode.team_event_refused)
            await teams.refuse_when_access_ends(session, before, change.vault, author.id)
            store_keys(session, change.vault, sealed_keys, needed=change.access.keys() - old.access.keys())
            await record_access(
                session, author, team_id, "shared_vault_access_changed", change.vault, old.access, change.access
            )
        case DeleteVault():
            await session.execute(delete(SharedVault).where(SharedVault.id == change.vault))
            _record(session, author, team_id, "shared_vault_deleted", old_value=change.vault)
    return None


async def _admit(session: AsyncSession, author: Account, team_id: str, change: AddMember) -> None:
    accepted = await session.scalar(
        _open_invitations()
        .where(
            TeamInvitation.team_id == team_id,
            TeamInvitation.invited_by == author.id,
            TeamInvitation.accepted_by == change.account,
        )
        .limit(1)
    )
    if accepted is None:
        raise ApiError(404, ErrorCode.team_invitation_not_found)
    account = await session.get(Account, change.account)
    if not teams.is_served(account):
        raise ApiError(404, ErrorCode.team_invitation_not_found)
    await _refuse_other_keys(session, change.account, team_log.PublicKeys(change.signing_key, change.receiving_key))
    await close_invitations(
        session,
        TeamInvitation.team_id == team_id,
        or_(
            TeamInvitation.accepted_by == change.account,
            (TeamInvitation.email == account.email) & TeamInvitation.accepted_by.is_(None),
        ),
    )
    member = await session.get(TeamMember, (team_id, change.account))
    if member is None:
        session.add(TeamMember(team_id=team_id, account_id=change.account, joined_at=clock.now()))
    else:
        member.removed_by_event = member.left_at = None
        member.joined_at = clock.now()


async def close_invitations(session: AsyncSession, *which) -> None:
    await session.execute(
        update(TeamInvitation).where(TeamInvitation.closed_at.is_(None), *which).values(closed_at=clock.now())
    )


def store_keys(session: AsyncSession, vault_id: str, sealed_keys: dict[str, str], *, needed: set[str]) -> None:
    if sealed_keys.keys() != needed:
        raise ApiError(422, ErrorCode.team_event_refused)
    for account_id, sealed_key in sealed_keys.items():
        session.add(SharedVaultKey(vault_id=vault_id, account_id=account_id, sealed_key=sealed_key))


async def _name(session: AsyncSession, account_id: str) -> str:
    account = await session.get(Account, account_id)
    return account.email if account else account_id


async def record_access(
    session: AsyncSession, author: Account, team_id: str, action: str, vault_id: str, old: dict, new: dict
) -> None:
    changed = sorted(id for id in old.keys() | new.keys() if old.get(id) != new.get(id))
    names = {id: await _name(session, id) for id in changed}

    def roles(access: dict) -> str:
        return ", ".join(f"{names[id]}: {access[id]}" for id in changed if id in access)

    _record(
        session,
        author,
        team_id,
        action,
        old_value=roles(old) or None,
        new_value=f"{vault_id}: {roles(new)}" if roles(new) else vault_id,
    )


async def _tell(mailer: Mailer, kind: str, account_id: str, **values: str) -> None:
    async with async_session() as session:
        account = await session.get(Account, account_id)
        if teams.is_served(account):
            await notify(mailer, session, to=account.email, locale=account.locale, kind=kind, **values)


async def _tell_invited(mailer: Mailer, email: str, **values: str) -> None:
    async with async_session() as session:
        account = await session.scalar(select(Account).where(Account.email == email))
        if teams.is_served(account) and account.email_verified_at is not None:
            await notify(mailer, session, to=account.email, locale=account.locale, kind="team_invited", **values)


@router.post(
    "/{team_id}/invitations",
    response_model=SentInvitation,
    status_code=201,
    operation_id="inviteToTeam",
    summary="Invite an email address to a team",
    description="The answer is the same whether an account with the address exists or not.",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_USE_TEAMS,
        NO_SUCH_TEAM,
        (409, "The address belongs to a member, or the account has not published its keys"),
        (422, "Not an email address"),
        (429, "The account sent the most invitations it can send in a day"),
    ),
)
async def invite(
    team_id: TeamId,
    body: NewInvitation,
    request: Request,
    background: BackgroundTasks,
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> SentInvitation:
    account = await locked_account(session, caller)
    team = await _team_to_invite_to(session, team_id, account)
    email = accounts.normalize_email(body.email)
    if not accounts.is_email(email):
        raise ApiError(422, ErrorCode.invalid_email)
    if await session.get(MemberKeys, account.id) is None:
        raise ApiError(409, ErrorCode.member_keys_missing)
    members = await teams.people(session, list(team.members))
    if any(member.email == email for member in members.values()):
        raise ApiError(409, ErrorCode.team_member_exists)
    sent_today = await session.scalar(
        select(func.count())
        .select_from(TeamInvitation)
        .where(TeamInvitation.invited_by == account.id, TeamInvitation.created_at > clock.now() - timedelta(days=1))
    )
    if sent_today >= INVITATIONS_PER_DAY:
        raise ApiError(429, ErrorCode.rate_limited)
    invitation = TeamInvitation(
        id=accounts.new_id(),
        team_id=team_id,
        email=email,
        invited_by=account.id,
        created_at=clock.now(),
        expires_at=clock.now() + INVITATION_DAYS,
    )
    session.add(invitation)
    _record(session, account, team_id, "team_invitation_sent", new_value=email)
    sent = await _sent_view(session, invitation)
    await session.commit()
    background.add_task(_tell_invited, request.app.state.mailer, email, by=account.email)
    return sent


async def _team_to_invite_to(session: AsyncSession, team_id: str, inviter: Account) -> team_log.Team:
    team = await teams.locked_team(session, team_id, to_change=False)
    member = await teams.membership(session, team_id, inviter.id)
    if member.removed_by_event is not None:
        raise ApiError(404, ErrorCode.team_not_found)
    if not teams.may_invite(team, inviter.id):
        raise ApiError(403, ErrorCode.team_role_required)
    return team


@router.post(
    "/invitations/{invitation_id}/accept",
    status_code=204,
    operation_id="acceptTeamInvitation",
    summary="Accept an invitation; the person who sent it then adds the account",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_USE_TEAMS,
        (404, "No such invitation, or it expired"),
        (409, "The account has not published its keys"),
    ),
)
async def accept(
    invitation_id: str, caller: Caller = Depends(team_caller), session: AsyncSession = Depends(get_db)
) -> Response:
    account = await locked_account(session, caller)
    if await session.get(MemberKeys, account.id) is None:
        raise ApiError(409, ErrorCode.member_keys_missing)
    if invitation_id not in {invitation.id for invitation in await _received(session, account)}:
        raise ApiError(404, ErrorCode.team_invitation_not_found)
    invitation = await session.get(TeamInvitation, invitation_id, with_for_update=True, populate_existing=True)
    if invitation is None or invitation.closed_at is not None:
        raise ApiError(404, ErrorCode.team_invitation_not_found)
    if invitation.accepted_by is None:
        invitation.accepted_by = account.id
        _record(session, account, invitation.team_id, "team_invitation_accepted", new_value=account.email)
    await session.commit()
    return Response(status_code=204)


VaultId = Annotated[str, Path(pattern=team_log.ID_PATTERN)]
OtherAccountId = Annotated[str, Path(pattern=team_log.ID_PATTERN)]


class NewNotice(BaseModel):
    stays_as_reader: bool


def _role_after(stays_as_reader: bool) -> str:
    return "reader" if stays_as_reader else "none"


async def _managed_vault(session: AsyncSession, team_id: str, vault_id: str, caller: Caller) -> team_log.Team:
    account = await locked_account(session, caller)
    team, vault = await teams.shared_vault(session, vault_id, account.id, to_change=True)
    if vault.team_id != team_id:
        raise ApiError(404, ErrorCode.shared_vault_not_found)
    if not team.manages(account.id, vault_id):
        raise ApiError(403, ErrorCode.team_role_required)
    await teams.refuse_when_access_ends(session, team, vault_id, account.id)
    return team


@router.put(
    "/{team_id}/vaults/{vault_id}/notices/{account_id}",
    status_code=204,
    operation_id="announceEndOfAccess",
    summary="Say that a member loses a shared vault or becomes a reader, before the vault gets a new key",
    description="From then on the server takes nothing more from that member for the vault. It has no effect on an"
    " owner.",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_TEAMS, (404, "The account has no such shared vault or member")),
)
async def announce_end_of_access(
    team_id: TeamId,
    vault_id: VaultId,
    account_id: OtherAccountId,
    body: NewNotice,
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> Response:
    team = await _managed_vault(session, team_id, vault_id, caller)
    if account_id not in team.vaults[vault_id].access:
        raise ApiError(404, ErrorCode.team_member_not_found)
    if account_id in team.owners:
        raise ApiError(403, ErrorCode.team_role_required)
    if body.stays_as_reader and team.vaults[vault_id].access[account_id] == "reader":
        return Response(status_code=204)
    key = (vault_id, account_id, caller.account.id)
    name = await _name(session, account_id)
    notice = await session.get(SharedVaultNotice, key)
    if notice is None:
        before = team.vaults[vault_id].access[account_id]
        notice = SharedVaultNotice(vault_id=vault_id, account_id=account_id, given_by=caller.account.id)
        session.add(notice)
    else:
        before = _role_after(notice.stays_as_reader)
    after = _role_after(body.stays_as_reader)
    notice.stays_as_reader = body.stays_as_reader
    if before != after:
        _record(
            session,
            caller.account,
            team_id,
            "shared_vault_access_ends",
            old_value=f"{name}: {before}",
            new_value=f"{vault_id}: {name}: {after}",
        )
    await session.commit()
    return Response(status_code=204)


@router.delete(
    "/{team_id}/vaults/{vault_id}/notices/{account_id}",
    status_code=204,
    operation_id="takeBackEndOfAccess",
    summary="Take the account's own notice back, or every notice about the member as an owner",
    responses=signed_in_errors(ACCOUNT_CANNOT_USE_TEAMS, (404, "The account has no such shared vault")),
)
async def take_back_end_of_access(
    team_id: TeamId,
    vault_id: VaultId,
    account_id: OtherAccountId,
    caller: Caller = Depends(team_caller),
    session: AsyncSession = Depends(get_db),
) -> Response:
    team = await _managed_vault(session, team_id, vault_id, caller)
    mine = [] if caller.account.id in team.owners else [SharedVaultNotice.given_by == caller.account.id]
    gone = await session.execute(
        delete(SharedVaultNotice).where(
            SharedVaultNotice.vault_id == vault_id, SharedVaultNotice.account_id == account_id, *mine
        )
    )
    if gone.rowcount:
        _record(
            session,
            caller.account,
            team_id,
            "shared_vault_access_stays",
            old_value=await _name(session, account_id),
            new_value=vault_id,
        )
    await session.commit()
    return Response(status_code=204)


@router.post(
    "/{team_id}/leave",
    status_code=204,
    operation_id="leaveTeam",
    summary="Leave a team; the server stops serving it to the account at once",
    responses=signed_in_errors(
        ACCOUNT_CANNOT_USE_TEAMS, NO_SUCH_TEAM, (409, "An owner has to stop being one before leaving")
    ),
)
async def leave(
    team_id: TeamId, caller: Caller = Depends(team_caller), session: AsyncSession = Depends(get_db)
) -> Response:
    account = await locked_account(session, caller)
    team = await teams.locked_team(session, team_id, to_change=True)
    member = await teams.membership(session, team_id, account.id)
    if member.removed_by_event is None:
        if account.id in team.owners and not team.deleted:
            raise ApiError(409, ErrorCode.team_owner_cannot_leave)
        _record(session, account, team_id, "team_left", old_value=account.email)
    member.left_at = clock.now()
    await close_invitations(session, TeamInvitation.team_id == team_id, TeamInvitation.invited_by == account.id)
    await session.commit()
    await teams.erase_without_accounts(session)
    return Response(status_code=204)
