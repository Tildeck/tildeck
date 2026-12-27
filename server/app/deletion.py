from sqlalchemy import delete
from sqlalchemy.ext.asyncio import AsyncSession

from app import audit, clock, settings_store, teams
from app.mailer import Mailer, notify
from app.models import Account, Invite
from app.protocol import ApiError, ErrorCode


def is_scheduled(account: Account) -> bool:
    return account.erase_at is not None


def is_due(account: Account) -> bool:
    return account.erase_at is not None and account.erase_at <= clock.now()


async def schedule(session: AsyncSession, mailer: Mailer, account: Account, *, shown_days: int) -> None:
    grace = await settings_store.get_days(session, "account_deletion_days")
    if grace.days < shown_days:
        raise ApiError(409, ErrorCode.deletion_days_changed, deletion_days=grace.days)
    if not grace:
        await erase(session, mailer, account, actor=account.email, source="user", tell_owner=True)
        return
    account.erase_at = clock.now() + grace
    audit.record(
        session,
        actor=account.email,
        source="user",
        action="account_deletion_requested",
        entity="account",
        entity_id=account.id,
        new_value=account.erase_at.strftime("%Y-%m-%d %H:%M UTC"),
    )
    await session.commit()
    await notify(
        mailer,
        session,
        to=account.email,
        locale=account.locale,
        kind="account_deletion",
        date=account.erase_at.strftime("%Y-%m-%d %H:%M UTC"),
    )


def restore(session: AsyncSession, account: Account, *, actor: str, source: str) -> None:
    account.erase_at = None
    audit.record(
        session,
        actor=actor,
        source=source,
        action="account_restored",
        entity="account",
        entity_id=account.id,
        new_value=account.email,
    )


async def erase(
    session: AsyncSession, mailer: Mailer, account: Account, *, actor: str, source: str, tell_owner: bool
) -> None:
    email, locale = account.email, account.locale
    audit.record(
        session,
        actor=actor,
        source=source,
        action="account_deleted",
        entity="account",
        entity_id=account.id,
        old_value=email,
    )
    await session.execute(delete(Invite).where(Invite.email == email))
    await session.execute(delete(Account).where(Account.id == account.id))
    await session.commit()
    await teams.erase_without_accounts(session)
    if tell_owner:
        await notify(mailer, session, to=email, locale=locale, kind="account_erased")
