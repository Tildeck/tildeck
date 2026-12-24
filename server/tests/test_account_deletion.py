import asyncio
import uuid
from datetime import timedelta

from sqlalchemy import text

from app import clock, housekeeping
from app.db import engine
from app.main import app
from tests.test_account_races import LOCK_ACCOUNT, answer, collected, entries, in_order, recovery, signin, stored
from tests.test_accounts import H, Keys, b64, bearer, device, link_from, mail, register, sealed, verify  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_sync import live, push
from tests.test_totp import turn_on


def delete(client, keys: Keys, token: str, **extra):
    body = {"auth_key": keys.auth_key, "deletion_days": 0, **extra}
    return client.post("/api/account/delete", json=body, headers=bearer(token))


def restore(client, keys: Keys, target: dict, token: str | None = None, **extra):
    body = {"email": keys.email, "auth_key": keys.auth_key, "device": target, **extra}
    return client.post("/api/account/restore", json=body, headers=bearer(token) if token else H)


def later(monkeypatch, **span) -> None:
    moment = clock.now() + timedelta(**span)
    monkeypatch.setattr(clock, "now", lambda: moment)


async def rows(table: str) -> int:
    async with engine.connect() as conn:
        return await conn.scalar(text(f"SELECT count(*) FROM {table}"))


async def test_a_deleted_account_is_locked_at_once_everywhere(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    _, phone_token = await collected(client, keys, token)
    waiting = device("Tablet")
    asked = await signin(client, keys, waiting)()
    approve_link = link_from(next(m for m in reversed(mail.sent) if "new device" in m.subject), "approve")

    assert answer(await delete(client, keys, token, auth_key=b64(32))) == (401, "invalid_credentials")
    res = await delete(client, keys, token)
    assert res.status_code == 200
    erase_at = res.json()["erase_at"]
    assert erase_at is not None

    for held in (token, phone_token):
        for call in (
            client.get("/api/account", headers=bearer(held)),
            client.get("/api/sync/records", headers=bearer(held)),
            delete(client, keys, held),
        ):
            refused = await call
            assert answer(refused) == (403, "account_deletion_scheduled")
            assert refused.json()["erase_at"] == erase_at
    claim = {"device_id": waiting["id"], "claim_token": asked.json()["claim_token"]}
    assert answer(await client.post("/api/devices/claim", json=claim, headers=H)) == (409, "device_pending")
    assert (await client.post(approve_link)).status_code == 410
    assert any("will be deleted" in m.subject for m in mail.sent)


async def test_signing_in_offers_a_restore_and_restores_nothing_alone(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    _, phone_token = await collected(client, keys, token)
    assert answer(await restore(client, keys, keys.device, token)) == (409, "deletion_not_scheduled")
    await delete(client, keys, token)

    for _ in range(2):
        offered = await signin(client, keys, keys.device)()
        assert answer(offered) == (403, "account_deletion_scheduled") and offered.json()["erase_at"]
    assert answer(await signin(client, keys, auth_key=b64(32))()) == (401, "invalid_credentials")
    assert answer(await restore(client, keys, keys.device, token, auth_key=b64(32))) == (401, "invalid_credentials")
    assert await stored(keys.email, "erase_at IS NOT NULL")

    restored = await restore(client, keys, keys.device, token)
    assert restored.status_code == 200 and restored.json()["status"] == "active"
    kept = restored.json()["signed_in"]["device_token"] == token
    assert kept, "a device that never gets this answer is still signed in"
    for held in (token, phone_token):
        assert (await client.get("/api/sync/records", headers=bearer(held))).status_code == 200
    assert any("was restored" in m.subject for m in mail.sent)


async def test_the_recovery_key_takes_back_an_account_that_a_thief_deleted(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    new = {"kdf": keys.kdf, "auth_key": b64(32), "wrap_pw": sealed()}
    change = {"auth_key": keys.auth_key, "new": new}
    assert (await client.post("/api/account/password", json=change, headers=bearer(token))).status_code == 204
    deleted = await delete(client, keys, token, auth_key=new["auth_key"])
    assert deleted.status_code == 200
    proof = {"email": keys.email, "recovery_auth_key": keys.recovery_auth_key}

    offered = await client.post("/api/account/recovery/start", json=proof, headers=H)
    assert offered.status_code == 200
    assert offered.json()["erase_at"] == deleted.json()["erase_at"], "the app can say what completing takes back"
    assert await stored(keys.email, "erase_at IS NOT NULL"), "starting restores nothing"

    recovered = await recovery(client, keys, device())()
    assert recovered.status_code == 200
    assert await stored(keys.email, "erase_at IS NULL")
    fresh = bearer(recovered.json()["device_token"])
    assert (await client.get("/api/account", headers=fresh)).status_code == 200
    assert answer(await client.get("/api/account", headers=bearer(token))) == (401, "unauthorized")
    assert await entries("account_restored") == 1 and await entries("recovery_used") == 1
    assert any("was restored" in m.subject for m in mail.sent)
    again = await client.post("/api/account/recovery/start", json=proof, headers=H)
    assert again.json()["erase_at"] is None


async def test_the_recovery_key_is_too_late_once_erasing_is_due(client, mail, monkeypatch):  # noqa: F811
    keys = Keys("user@example.test")
    await delete(client, keys, await register(client, keys))
    later(monkeypatch, days=7, seconds=1)
    assert answer(await recovery(client, keys, device())()) == (401, "recovery_failed")


async def test_a_device_without_its_token_restores_but_waits_for_approval(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await delete(client, keys, token)

    for target in (keys.device, device("New phone")):
        res = await restore(client, keys, target)
        assert res.status_code in (202, 409), res.status_code
    assert await stored(keys.email, "erase_at IS NULL")
    async with engine.connect() as conn:
        statuses = (await conn.execute(text("SELECT status FROM devices"))).scalars().all()
    assert statuses == ["pending"], "the password alone, with a known device id, opens nothing"


async def test_one_code_covers_the_offer_and_the_restore(client, mail, monkeypatch):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    phone = await turn_on(client, token, monkeypatch)
    assert (await delete(client, keys, token, totp_code=phone.next())).status_code == 200

    assert answer(await signin(client, keys, keys.device)()) == (401, "totp_required")
    code = phone.next()
    offered = await signin(client, keys, keys.device, totp_code=code)()
    assert answer(offered) == (403, "account_deletion_scheduled")
    assert answer(await restore(client, keys, keys.device, token)) == (401, "totp_required")
    assert (await restore(client, keys, keys.device, token, totp_code=code)).status_code == 200


async def test_the_server_erases_a_due_account_and_tells_its_owner(panel, client, mail, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    await panel.post("/api/admin/invites", json={"email": "user@example.test"}, headers=csrf)
    keys, kept = Keys("user@example.test"), Keys("kept@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    await push(client, bearer(token), live(str(uuid.uuid4()), 1))
    await register(client, kept)
    await delete(client, keys, token)

    await housekeeping.tidy(mail)
    assert await rows("accounts") == 2, "nothing is erased during the grace period"
    later(monkeypatch, days=7, seconds=1)
    assert answer(await signin(client, keys)()) == (401, "invalid_credentials"), "too late to restore"
    assert answer(await restore(client, keys, keys.device, token)) == (401, "invalid_credentials")
    await housekeeping.tidy(mail)

    assert await stored(kept.email, "count(*)") == 1
    assert [await rows(t) for t in ("accounts", "records", "devices", "invites")] == [1, 0, 1, 0]
    assert sum("was deleted" in m.subject for m in mail.sent) == 1
    assert await entries("account_deleted") == 1
    assert answer(await client.get("/api/account", headers=bearer(token))) == (401, "unauthorized")
    async with engine.connect() as conn:
        entry = (await conn.execute(text("SELECT source, old_value FROM audit_entries ORDER BY id DESC"))).first()
    assert tuple(entry) == ("system", keys.email)


async def test_workers_that_find_the_same_due_account_erase_it_once(client, mail, monkeypatch):  # noqa: F811
    for i in range(4):
        keys = Keys(f"user{i}@example.test")
        await delete(client, keys, await register(client, keys))
    later(monkeypatch, days=8)
    await asyncio.gather(*(housekeeping.erase_due_accounts(mail) for _ in range(4)))
    assert await rows("accounts") == 0
    assert await entries("account_deleted") == 4
    assert sum("was deleted" in m.subject for m in mail.sent) == 4


async def test_a_running_server_erases_on_its_own_after_a_restart(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    await delete(client, keys, await register(client, keys))
    async with engine.begin() as conn:
        await conn.execute(text("UPDATE accounts SET erase_at = now() - interval '1 day'"))
    async with app.router.lifespan_context(app):
        for _ in range(100):
            if await rows("accounts") == 0:
                break
            await asyncio.sleep(0.05)
    assert await rows("accounts") == 0


async def test_without_a_grace_period_the_account_is_erased_at_once(client, mail, monkeypatch):  # noqa: F811
    monkeypatch.setenv("ACCOUNT_DELETION_DAYS", "0")
    keys = Keys("user@example.test")
    token = await register(client, keys)
    promised = await delete(client, keys, token, deletion_days=7)
    assert answer(promised) == (409, "deletion_days_changed"), "the user was told of a week"
    assert promised.json()["deletion_days"] == 0
    assert await rows("accounts") == 1
    assert (await client.get("/api/account", headers=bearer(token))).json()["deletion_days"] == 0
    res = await delete(client, keys, token)
    assert (res.status_code, res.json()) == (200, {"erase_at": None})
    assert await rows("accounts") == 0
    assert [m.subject for m in mail.sent if "deleted" in m.subject] == ["Your Tildeck account was deleted"]


async def test_an_administrator_sees_restores_and_erases(panel, client, mail, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    keys = Keys("user@example.test")
    token = await register(client, keys)
    account_id = await stored(keys.email, "id")
    path = f"/api/admin/users/{account_id}"
    assert (await panel.get(path)).json()["erase_at"] is None
    await delete(client, keys, token)
    [row] = (await panel.get("/api/admin/users")).json()
    assert row["erase_at"] is not None

    assert (await panel.post(f"{path}/restore", headers=csrf)).status_code == 204
    assert (await panel.get(path)).json()["erase_at"] is None
    assert (await client.get("/api/account", headers=bearer(token))).status_code == 200
    assert await entries("account_restored") == 1

    await delete(client, keys, token)
    assert (await panel.delete(path, headers=csrf)).status_code == 204
    assert await rows("accounts") == 0
    assert any("was deleted" in m.subject for m in mail.sent)


async def test_nobody_restores_an_account_whose_data_is_due_to_be_erased(panel, client, mail, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    keys = Keys("user@example.test")
    token = await register(client, keys)
    path = f"/api/admin/users/{await stored(keys.email, 'id')}"
    await delete(client, keys, token)
    async with engine.begin() as conn:
        await conn.execute(text("UPDATE accounts SET erase_at = now() - interval '1 second'"))

    assert answer(await panel.post(f"{path}/restore", headers=csrf)) == (404, "not_found")
    assert answer(await restore(client, keys, keys.device, token)) == (401, "invalid_credentials")
    assert answer(await recovery(client, keys, device())()) == (401, "recovery_failed")
    assert await stored(keys.email, "erase_at IS NOT NULL")
    assert await entries("account_restored") == 0
    assert not any("was restored" in m.subject for m in mail.sent)


async def test_a_restored_account_that_stays_disabled_is_not_promised_sync(panel, client, mail, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    keys = Keys("user@example.test")
    token = await register(client, keys)
    path = f"/api/admin/users/{await stored(keys.email, 'id')}"
    await delete(client, keys, token)
    await panel.post(f"{path}/disable", headers=csrf)
    [row] = (await panel.get("/api/admin/users")).json()
    assert row["disabled"] is True and row["erase_at"] is not None

    assert (await panel.post(f"{path}/restore", headers=csrf)).status_code == 204
    assert answer(await client.get("/api/account", headers=bearer(token))) == (403, "account_disabled")
    [told] = [m for m in mail.sent if "was restored" in m.subject]
    assert "still disabled" in told.body and "can sync again only after the administrator" in told.body


async def test_a_push_that_waits_on_the_deletion_stores_nothing(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    change = {"changes": [live(str(uuid.uuid4()), 1)]}

    race = await in_order(
        LOCK_ACCOUNT,
        {"e": keys.email},
        lambda: delete(client, keys, token),
        lambda: client.post("/api/sync/records", json=change, headers=bearer(token)),
    )

    assert [answer(a) for a in race.answers] == [(200, None), (403, "account_deletion_scheduled")], race
    assert race.queued, race
    assert await rows("records") == 0


async def test_expired_links_and_sessions_are_forgotten(panel, client, mail, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    await register(client, Keys("user@example.test"))
    await housekeeping.tidy(mail)
    assert [await rows(t) for t in ("email_tokens", "admin_sessions")] == [1, 1]
    later(monkeypatch, hours=25)
    await housekeeping.tidy(mail)
    assert [await rows(t) for t in ("email_tokens", "admin_sessions")] == [0, 0]
