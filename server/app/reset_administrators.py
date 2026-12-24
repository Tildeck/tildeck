import asyncio
import sys

from sqlalchemy import delete, or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app import audit
from app.db import async_session, engine
from app.models import Account, Admin, Setting

LOST_KEY = "--encryption-key-lost"


async def _remove_what_the_lost_key_encrypted(session: AsyncSession) -> None:
    keys = sorted((await session.scalars(delete(Setting).returning(Setting.key))).all())
    if keys:
        audit.record(
            session,
            actor="command line",
            source="system",
            action="settings_removed",
            entity="setting",
            new_value=", ".join(keys),
        )
    accounts = await session.scalars(
        select(Account)
        .where(or_(Account.totp_secret_encrypted.is_not(None), Account.totp_pending_encrypted.is_not(None)))
        .with_for_update()
    )
    for account in accounts.all():
        if account.totp_secret_encrypted is not None:
            audit.record(
                session,
                actor="command line",
                source="system",
                action="totp_disabled",
                entity="account",
                entity_id=account.id,
                new_value=account.email,
            )
        account.totp_secret_encrypted = account.totp_pending_encrypted = account.totp_last_step = None


async def reset_administrators(*, encryption_key_lost: bool = False) -> list[str]:
    async with async_session() as session:
        names = list((await session.scalars(select(Admin.username).with_for_update())).all())
        await session.execute(delete(Admin))
        audit.record(
            session,
            actor="command line",
            source="system",
            action="administrators_removed",
            entity="admin",
            new_value=", ".join(names),
        )
        if encryption_key_lost:
            await _remove_what_the_lost_key_encrypted(session)
        await session.commit()
    return names


async def main(arguments: list[str]) -> None:
    if arguments not in ([], [LOST_KEY]):
        sys.exit(f"Nothing was changed. The only option is {LOST_KEY}.")
    names = await reset_administrators(encryption_key_lost=bool(arguments))
    await engine.dispose()
    print(f"Removed {len(names)} administrator(s). Restart the server to get a new setup token.")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1:]))
