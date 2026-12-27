from datetime import datetime

from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app import audit, clock, team_log, teams
from app.models import Account, SharedRecord, SharedVault, Team, TeamInvitation, TeamMember
from app.protocol import ApiError, ErrorCode
from app.routers.teams import close_invitations, id_in_path


class TeamRow(BaseModel):
    id: str = Field(description="In base64url without padding, as the routes take it")
    name: str
    created_at: datetime
    members: int
    vaults: int
    managed: bool = Field(description="The server still serves one of its owners")


class TeamList(BaseModel):
    teams_on: bool
    teams: list[TeamRow]


class VaultRole(BaseModel):
    vault_id: str
    role: team_log.Role


class TeamMemberRow(BaseModel):
    account_id: str
    email: str | None = Field(description="Absent when the account was deleted")
    owner: bool
    roles: list[VaultRole]
    joined_at: datetime | None
    left_at: datetime | None
    cut_off_at: datetime | None


class SharedVaultRow(BaseModel):
    id: str
    records: int
    storage_bytes: int


class TeamDetail(TeamRow):
    teams_on: bool
    member_list: list[TeamMemberRow]
    vault_list: list[SharedVaultRow]


class UserTeam(BaseModel):
    id: str
    name: str
    owner: bool
    joined_at: datetime | None
    left_at: datetime | None
    cut_off_at: datetime | None


def _existing_teams():
    return select(Team).where(Team.deleted_at.is_(None))


async def _existing_team(session: AsyncSession, team_id: str, *, to_change: bool = False) -> Team:
    query = _existing_teams().where(Team.id == team_id)
    team = await session.scalar(query.with_for_update() if to_change else query)
    if team is None:
        raise ApiError(404, ErrorCode.not_found)
    return team


async def _served_members(session: AsyncSession, *which) -> set[tuple[str, str]]:
    rows = await session.execute(
        select(TeamMember.team_id, TeamMember.account_id)
        .join(Account, Account.id == TeamMember.account_id)
        .where(teams.IS_IN_TEAM, Account.disabled_at.is_(None), Account.erase_at.is_(None), *which)
    )
    return {(team_id, account_id) for team_id, account_id in rows}


def _row(team: Team, state: team_log.Team, served: set[tuple[str, str]]) -> TeamRow:
    return TeamRow(
        id=id_in_path(team.id),
        name=state.name,
        created_at=team.created_at,
        members=len(state.members),
        vaults=len(state.vaults),
        managed=any((team.id, owner) in served for owner in state.owners),
    )


async def every_team(session: AsyncSession) -> TeamList:
    served = await _served_members(session)
    found = (await session.scalars(_existing_teams().order_by(Team.created_at.desc()))).all()
    return TeamList(
        teams_on=await teams.is_on(session),
        teams=[_row(team, await teams.replayed(session, team.id), served) for team in found],
    )


async def one_team(session: AsyncSession, team_id: str) -> TeamDetail:
    team = await _existing_team(session, team_id)
    state = await teams.replayed(session, team_id)
    row = _row(team, state, await _served_members(session, TeamMember.team_id == team_id))
    return TeamDetail(
        **row.model_dump(),
        teams_on=await teams.is_on(session),
        member_list=await _member_list(session, team_id, state),
        vault_list=await _vault_list(session, team_id),
    )


async def _member_list(session: AsyncSession, team_id: str, state: team_log.Team) -> list[TeamMemberRow]:
    rows = await session.execute(
        select(TeamMember, Account)
        .outerjoin(Account, Account.id == TeamMember.account_id)
        .where(TeamMember.team_id == team_id, TeamMember.account_id.in_(state.members))
        .order_by(TeamMember.joined_at, TeamMember.account_id)
    )
    return [
        TeamMemberRow(
            account_id=member.account_id,
            email=account.email if account else None,
            owner=member.account_id in state.owners,
            roles=[
                VaultRole(vault_id=vault_id, role=vault.access[member.account_id])
                for vault_id, vault in sorted(state.vaults.items())
                if member.account_id in vault.access
            ],
            joined_at=member.joined_at,
            left_at=member.left_at,
            cut_off_at=member.cut_off_at,
        )
        for member, account in rows
    ]


async def _vault_list(session: AsyncSession, team_id: str) -> list[SharedVaultRow]:
    rows = await session.execute(
        select(
            SharedVault.id,
            func.count(SharedRecord.id).filter(SharedRecord.deleted.is_(False)),
            func.coalesce(func.sum(func.octet_length(SharedRecord.ct)), 0),
        )
        .outerjoin(SharedRecord, SharedRecord.vault_id == SharedVault.id)
        .where(SharedVault.team_id == team_id)
        .group_by(SharedVault.id)
        .order_by(SharedVault.id)
    )
    return [SharedVaultRow(id=id, records=records, storage_bytes=int(storage)) for id, records, storage in rows]


async def teams_of(session: AsyncSession, account_id: str) -> list[UserTeam]:
    rows = (
        await session.execute(
            select(Team, TeamMember)
            .join(TeamMember, TeamMember.team_id == Team.id)
            .where(
                TeamMember.account_id == account_id, TeamMember.removed_by_event.is_(None), Team.deleted_at.is_(None)
            )
            .order_by(TeamMember.joined_at, Team.id)
        )
    ).all()
    found = []
    for team, member in rows:
        state = await teams.replayed(session, team.id)
        found.append(
            UserTeam(
                id=id_in_path(team.id),
                name=state.name,
                owner=account_id in state.owners,
                joined_at=member.joined_at,
                left_at=member.left_at,
                cut_off_at=member.cut_off_at,
            )
        )
    return found


async def set_cut_off(session: AsyncSession, team_id: str, account_id: str, *, cut_off: bool, actor: str) -> None:
    await _existing_team(session, team_id, to_change=True)
    member = await session.get(TeamMember, (team_id, account_id))
    account = await session.get(Account, account_id)
    if member is None or member.removed_by_event is not None or account is None:
        raise ApiError(404, ErrorCode.not_found)
    if member.left_at is not None or (member.cut_off_at is not None) == cut_off:
        return
    member.cut_off_at = clock.now() if cut_off else None
    if cut_off:
        await close_invitations(session, TeamInvitation.team_id == team_id, TeamInvitation.invited_by == account_id)
    audit.record(
        session,
        actor=actor,
        source="admin",
        action="team_member_cut_off" if cut_off else "team_member_cut_off_taken_back",
        entity="team",
        entity_id=team_id,
        new_value=account.email,
    )
    await session.commit()
