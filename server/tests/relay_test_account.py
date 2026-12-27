import asyncio
import json
import secrets
from datetime import timedelta
from urllib.request import Request, urlopen

from test_accounts import Keys

from app import accounts, clock
from app.db import async_session
from app.models import Invite

SERVER = "http://127.0.0.1:8080"


async def invite(emails: list[str]) -> list[str]:
    codes = [secrets.token_urlsafe(12) for _ in emails]
    async with async_session() as session:
        for email, code in zip(emails, codes, strict=True):
            session.add(
                Invite(
                    id=accounts.new_id(),
                    code_hash=accounts.token_hash(code),
                    email=email,
                    created_by="test",
                    expires_at=clock.now() + timedelta(hours=6),
                )
            )
        await session.commit()
    return codes


def post(path: str, body: dict, token: str | None = None) -> dict:
    headers = {"Content-Type": "application/json", "Tildeck-Protocol": "1"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with urlopen(Request(SERVER + path, json.dumps(body).encode(), headers), timeout=30) as answer:
        return json.load(answer)


keys = Keys("relay@example.com")
code, *team_codes = asyncio.run(invite([keys.email, "dana@example.com", "noam@example.com"]))
registration = keys.register_body() | {"invite_code": code}
device_token = post("/api/account/register", registration)["device_token"]
added = post("/api/relay/agents", {"name": "Test network"}, device_token)
print(added["token"], added["agent"]["id"], device_token, keys.device["id"], ",".join(team_codes))
