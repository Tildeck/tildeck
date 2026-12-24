"""What the server does on its own while it runs: erases accounts whose grace
period ended and forgets expired links, sessions, and attempt counters.
Safe with several processes on one database."""

import asyncio
import logging

from fastapi import FastAPI
from sqlalchemy import delete, or_, select

from app import admins, clock, deletion
from app.db import async_session
from app.mailer import Mailer
from app.models import Account, AdminSession, EmailToken
from app.routers import account, admin

logger = logging.getLogger("tildeck.housekeeping")

INTERVAL_SECONDS = 60


async def run(app: FastAPI) -> None:
    while True:
        try:
            await tidy(app.state.mailer)
        except Exception:  # noqa: BLE001 - the next round tries again
            logger.exception("Housekeeping failed; it runs again in %s seconds", INTERVAL_SECONDS)
        await asyncio.sleep(INTERVAL_SECONDS)


async def tidy(mailer: Mailer) -> None:
    await erase_due_accounts(mailer)
    await forget_expired()
    account.limiter.forget_idle()
    admin.limiter.forget_idle()


async def erase_due_accounts(mailer: Mailer) -> None:
    async with async_session() as session:
        due = (await session.scalars(select(Account.id).where(Account.erase_at <= clock.now()))).all()
    for account_id in due:
        try:
            await _erase_if_due(mailer, account_id)
        except Exception:  # noqa: BLE001 - one account must not keep the others from being erased
            logger.exception("Could not erase account %s; it is tried again", account_id)


async def _erase_if_due(mailer: Mailer, account_id: str) -> None:
    async with async_session() as session:
        due = await session.scalar(
            select(Account)
            .where(Account.id == account_id, Account.erase_at <= clock.now())
            .with_for_update(skip_locked=True)
        )
        if due is None:
            return
        await deletion.erase(session, mailer, due, actor="system", source="system", tell_owner=True)
        logger.info("Erased account %s, whose deletion was due", account_id)


async def forget_expired() -> None:
    now = clock.now()
    async with async_session() as session:
        await session.execute(delete(EmailToken).where(EmailToken.expires_at < now))
        await session.execute(
            delete(AdminSession).where(
                or_(
                    AdminSession.last_seen_at < now - admins.SESSION_IDLE,
                    AdminSession.created_at < now - admins.SESSION_MAX,
                )
            )
        )
        await session.commit()
