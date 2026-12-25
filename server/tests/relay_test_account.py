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


async def invite(email: str) -> str:
    code = secrets.token_urlsafe(12)
    async with async_session() as session:
        session.add(
            Invite(
                id=accounts.new_id(),
                code_hash=accounts.token_hash(code),
                email=email,
                created_by="test",
                expires_at=clock.now() + timedelta(minutes=5),
            )
        )
        await session.commit()
    return code


def post(path: str, body: dict, token: str | None = None) -> dict:
    headers = {"Content-Type": "application/json", "Tildeck-Protocol": "1"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with urlopen(Request(SERVER + path, json.dumps(body).encode(), headers), timeout=30) as answer:
        return json.load(answer)


keys = Keys("relay@example.com")
registration = keys.register_body() | {"invite_code": asyncio.run(invite(keys.email))}
device_token = post("/api/account/register", registration)["device_token"]
added = post("/api/relay/agents", {"name": "Test network"}, device_token)
print(added["token"], added["agent"]["id"], device_token, keys.device["id"])
