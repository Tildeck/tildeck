from typing import Annotated

from fastapi import APIRouter, Depends
from pydantic import AfterValidator, BaseModel
from sqlalchemy.ext.asyncio import AsyncSession

from app import teams
from app.db import get_db
from app.models import MemberKeys
from app.protocol import require_protocol
from app.routers.account import Caller, current_device, locked_account, refuse_unverified, signed_in_errors
from app.team_log import thirty_two_bytes

router = APIRouter(prefix="/api/teams", tags=["teams"], dependencies=[Depends(require_protocol)])

ACCOUNT_CANNOT_USE_TEAMS = (
    403,
    "The email address is not confirmed, the account is disabled, is being deleted, or has to turn two-factor sign-in"
    " on first, or this server does not allow teams",
)


def _public_key(value: str) -> str:
    thirty_two_bytes(value)
    return value


PublicKey = Annotated[str, AfterValidator(_public_key)]


class NewMemberKeys(BaseModel):
    signing_key: PublicKey
    receiving_key: PublicKey


class MemberKeysView(BaseModel):
    account_id: str
    signing_key: str
    receiving_key: str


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
    body: NewMemberKeys, caller: Caller = Depends(current_device), session: AsyncSession = Depends(get_db)
) -> MemberKeysView:
    refuse_unverified(caller)
    await teams.refuse_when_off(session)
    account = await locked_account(session, caller)
    keys = await session.get(MemberKeys, account.id)
    if keys is None:
        keys = MemberKeys(account_id=account.id, signing_key=body.signing_key, receiving_key=body.receiving_key)
        session.add(keys)
    published = MemberKeysView(
        account_id=keys.account_id, signing_key=keys.signing_key, receiving_key=keys.receiving_key
    )
    await session.commit()
    return published
