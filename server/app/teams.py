import base64
import hashlib
from collections import OrderedDict

from nacl.exceptions import CryptoError
from nacl.signing import VerifyKey
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app import settings_store, team_log
from app.models import Account, RestoreNumber, SharedVault, Team, TeamEvent, TeamMember
from app.protocol import ApiError, ErrorCode

RECORD_SIGNATURE_CONTEXT = "tildeck:shared-record-signature:v1"
TEAMS_KEPT_IN_MEMORY = 1000

_replayed: OrderedDict[str, team_log.Team] = OrderedDict()


async def is_on(session: AsyncSession) -> bool:
    return await settings_store.get_value(session, "teams") == "on"


async def refuse_when_off(session: AsyncSession) -> None:
    if not await is_on(session):
        raise ApiError(403, ErrorCode.teams_disabled)


async def restore_number(session: AsyncSession) -> str:
    return (await session.scalars(select(RestoreNumber.value))).one()


async def replayed(session: AsyncSession, team_id: str) -> team_log.Team:
    team = _replayed.pop(team_id, None)
    events = await session.scalars(
        select(TeamEvent)
        .where(TeamEvent.team_id == team_id, TeamEvent.number > (team.number if team else 0))
        .order_by(TeamEvent.number)
    )
    for row in events:
        if team is None:
            team = team_log.start(row.event, row.signature)
        else:
            team = team_log.follow(team, row.event, row.signature)
    if team is None:
        raise ApiError(404, ErrorCode.team_not_found)
    _replayed[team_id] = team
    if len(_replayed) > TEAMS_KEPT_IN_MEMORY:
        _replayed.popitem(last=False)
    return team


async def membership(session: AsyncSession, team_id: str, account_id: str) -> TeamMember:
    member = await session.get(TeamMember, (team_id, account_id), populate_existing=True)
    if member is None:
        raise ApiError(404, ErrorCode.team_not_found)
    return member


async def locked_team(session: AsyncSession, team_id: str, *, to_change: bool) -> team_log.Team:
    lock = select(Team.id).where(Team.id == team_id)
    found = await session.scalar(lock.with_for_update() if to_change else lock.with_for_update(read=True))
    if found is None:
        raise ApiError(404, ErrorCode.team_not_found)
    return await replayed(session, team_id)


async def shared_vault(
    session: AsyncSession, vault_id: str, account_id: str, *, to_change: bool = False
) -> tuple[team_log.Team, SharedVault]:
    vault = await session.get(SharedVault, vault_id)
    if vault is None:
        raise ApiError(404, ErrorCode.shared_vault_not_found)
    if to_change:
        team = await locked_team(session, vault.team_id, to_change=False)
        vault = await session.get(SharedVault, vault_id, with_for_update=True, populate_existing=True)
    else:
        team = await replayed(session, vault.team_id)
    state = team.vaults.get(vault_id)
    if vault is None or state is None or team.deleted or account_id not in state.access:
        raise ApiError(404, ErrorCode.shared_vault_not_found)
    return team, vault


async def people(session: AsyncSession, account_ids: list[str]) -> dict[str, Account]:
    accounts = await session.scalars(select(Account).where(Account.id.in_(account_ids)))
    return {account.id: account for account in accounts}


def is_served(account: Account | None) -> bool:
    return account is not None and account.disabled_at is None and account.erase_at is None


def may_invite(team: team_log.Team, account_id: str) -> bool:
    return not team.deleted and (
        account_id in team.owners or any(team.manages(account_id, vault) for vault in team.vaults)
    )


def record_signature_holds(
    keys: team_log.PublicKeys,
    *,
    team_id: str,
    vault_id: str,
    generation: int,
    record_id: str,
    version: int,
    deleted: bool,
    author: str,
    nonce: str,
    ct: str,
    signature: str,
) -> bool:
    content = team_log.text_of(hashlib.blake2b(base64.b64decode(ct), digest_size=32).digest())
    signed = (
        RECORD_SIGNATURE_CONTEXT,
        team_id,
        vault_id,
        str(generation),
        record_id,
        str(version),
        str(int(deleted)),
        author,
        nonce,
        content,
    )
    try:
        VerifyKey(keys.signing).verify("|".join(signed).encode(), base64.b64decode(signature))
    except CryptoError, ValueError:
        return False
    return True
