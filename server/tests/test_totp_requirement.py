"""A server that requires two-factor sign-in of every account."""

from datetime import timedelta

import pytest

from app import clock, totp_policy
from app.db import async_session
from tests.test_account_races import answer, collected, signin, stored
from tests.test_accounts import H, Keys, bearer, device, mail, register, verify  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_totp import turn_on


@pytest.fixture
def move(monkeypatch):
    start = clock.now()
    monkeypatch.setattr(clock, "now", lambda: start)

    def to(**span) -> None:
        monkeypatch.setattr(clock, "now", lambda: start + timedelta(**span))

    return to


async def require(monkeypatch, value: str = "on") -> None:
    monkeypatch.setenv("REQUIRE_TOTP", value)
    async with async_session() as session:
        await totp_policy.note_when_required(session)
        await session.commit()


def pull(client, token: str):
    return client.get("/api/sync/records", headers=bearer(token))


async def test_a_signed_in_device_syncs_until_the_grace_ends_and_again_once_it_is_on(client, mail, monkeypatch, move):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    move(minutes=1)
    await require(monkeypatch)
    monkeypatch.setenv("REQUIRE_TOTP_GRACE_DAYS", "3")
    move(minutes=2)

    view = (await client.get("/api/account", headers=bearer(token))).json()
    assert view["totp_required"] is True and view["totp_required_from"] is not None
    assert (await pull(client, token)).status_code == 200

    await require(monkeypatch)
    move(days=3, minutes=2)
    assert answer(await pull(client, token)) == (403, "totp_setup_required")
    push = await client.post("/api/sync/records", json={"changes": []}, headers=bearer(token))
    assert answer(push) == (403, "totp_setup_required")
    assert (await client.get("/api/account", headers=bearer(token))).status_code == 200

    await turn_on(client, token, monkeypatch)
    assert (await pull(client, token)).status_code == 200
    view = (await client.get("/api/account", headers=bearer(token))).json()
    assert view["totp_required_from"] is None
    off = await client.post("/api/account/totp/disable", json={"code": "000000"}, headers=bearer(token))
    assert answer(off) == (409, "totp_required_by_server")


async def test_a_new_sign_in_without_it_can_only_turn_it_on(client, mail, monkeypatch, move):  # noqa: F811
    keys = Keys("user@example.test")
    first = await register(client, keys)
    await verify(client, mail, keys)
    move(minutes=1)
    await require(monkeypatch)
    move(minutes=2)
    phone, token = await collected(client, keys, first)

    assert answer(await pull(client, token)) == (403, "totp_setup_required")
    refused = await client.post(f"/api/devices/{device()['id']}/approve", headers=bearer(token))
    assert answer(refused) == (403, "totp_setup_required")
    assert (await pull(client, first)).status_code == 200, "the earlier device has its grace"

    await turn_on(client, token, monkeypatch)
    assert (await pull(client, token)).status_code == 200
    assert answer(await signin(client, keys, phone)()) == (401, "totp_required")


async def test_a_sign_in_says_that_it_must_be_turned_on(client, mail, monkeypatch, move):  # noqa: F811
    await require(monkeypatch)
    move(minutes=1)
    keys = Keys("user@example.test")
    res = await client.post("/api/account/register", json=keys.register_body(), headers=H)
    assert res.json()["totp_setup_required"] is True
    await verify(client, mail, keys)
    token = res.json()["device_token"]
    assert answer(await pull(client, token)) == (403, "totp_setup_required")
    assert (await client.post(f"/api/devices/{keys.device['id']}/revoke", headers=bearer(token))).status_code == 204


async def test_an_administrator_turns_the_requirement_on_and_off(panel, client, mail, monkeypatch, move):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)

    async def save(**values):
        return answer(await panel.put("/api/admin/settings", json={"values": values}, headers=csrf))

    move(minutes=1)
    assert await save(require_totp="yes") == (422, "invalid_request")
    assert await save(require_totp="on", require_totp_grace_days="0") == (204, None)
    assert answer(await pull(client, token)) == (403, "totp_setup_required")
    assert await save(require_totp="off") == (204, None)
    assert (await pull(client, token)).status_code == 200
    assert await save(require_totp="on", require_totp_grace_days="1") == (204, None)
    assert (await pull(client, token)).status_code == 200, "the grace starts again with the requirement"


async def test_an_administrator_still_turns_it_off_for_a_lost_authenticator(panel, client, mail, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    await require(monkeypatch)
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    await turn_on(client, token, monkeypatch)
    assert (await pull(client, token)).status_code == 200
    path = f"/api/admin/users/{await stored(keys.email, 'id')}/totp/disable"
    assert (await panel.post(path, headers=csrf)).status_code == 204
    assert answer(await pull(client, token)) == (403, "totp_setup_required")
    await turn_on(client, token, monkeypatch)
    assert (await pull(client, token)).status_code == 200
