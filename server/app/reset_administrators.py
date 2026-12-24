"""Removes every administrator, for an operator who lost the password or the
authenticator. The next start prints a new setup token.

    python -m app.reset_administrators
"""

import asyncio

from sqlalchemy import delete, select

from app import audit
from app.db import async_session, engine
from app.models import Admin


async def reset_administrators() -> list[str]:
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
        await session.commit()
    return names


async def main() -> None:
    names = await reset_administrators()
    await engine.dispose()
    print(f"Removed {len(names)} administrator(s). Restart the server to get a new setup token.")


if __name__ == "__main__":
    asyncio.run(main())
