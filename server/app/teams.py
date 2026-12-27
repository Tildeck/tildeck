from sqlalchemy.ext.asyncio import AsyncSession

from app import settings_store
from app.protocol import ApiError, ErrorCode


async def is_on(session: AsyncSession) -> bool:
    return await settings_store.get_value(session, "teams") == "on"


async def refuse_when_off(session: AsyncSession) -> None:
    if not await is_on(session):
        raise ApiError(403, ErrorCode.teams_disabled)
