from datetime import datetime

from sqlalchemy import delete
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from app import clock, settings_store
from app.models import Account, Device, Milestone

REQUIRED_SINCE = "totp_required"


async def is_required(session: AsyncSession) -> bool:
    return await settings_store.get_value(session, "require_totp") == "on"


async def note_when_required(session: AsyncSession) -> None:
    if await is_required(session):
        await session.execute(
            insert(Milestone).values(name=REQUIRED_SINCE, reached_at=clock.now()).on_conflict_do_nothing()
        )
    else:
        await session.execute(delete(Milestone).where(Milestone.name == REQUIRED_SINCE))


async def setup_deadline(session: AsyncSession, account: Account, device: Device) -> datetime | None:
    if account.totp_secret_encrypted is not None or not await is_required(session):
        return None
    milestone = await session.get(Milestone, REQUIRED_SINCE)
    since = milestone.reached_at if milestone else clock.now()
    if device.signed_in_at is not None and device.signed_in_at >= since:
        return device.signed_in_at
    return since + await settings_store.get_days(session, "require_totp_grace_days")


async def is_blocked(session: AsyncSession, account: Account, device: Device) -> bool:
    deadline = await setup_deadline(session, account, device)
    return deadline is not None and deadline <= clock.now()
