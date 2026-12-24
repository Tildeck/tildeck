"""What a signed-in user changes about their own account: the recovery key,
the email address, and the other devices."""

import pytest
from sqlalchemy import text

from app import accounts, mailer
from app.db import engine
from app.main import app
from tests.test_account_races import LOCK_ACCOUNT, answer, collected, entries, in_order, recovery, signin, stored
from tests.test_accounts import H, Keys, b64, bearer, device, link_from, mail, register, sealed, verify  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_totp import turn_on


def replace_key(client, keys: Keys, token: str, new_key: str, **extra):
    body = {"auth_key": keys.auth_key, "recovery_auth_key": new_key, "wrap_rk": sealed(), **extra}
    return client.post("/api/account/recovery-key", json=body, headers=bearer(token))


def request_address(client, keys: Keys, token: str, email: str, **extra):
    return client.post(
        "/api/account/email", json={"auth_key": keys.auth_key, "email": email, **extra}, headers=bearer(token)
    )


def message_to(mail, address: str, subject: str) -> mailer.Mail:  # noqa: F811
    return next(m for m in reversed(mail.sent) if m.to == address and subject in m.subject)


async def salt_of(client, email: str) -> str:
    res = await client.post("/api/account/prelogin", json={"email": email}, headers=H)
    return res.json()["kdf"]["salt"]


async def view(client, token: str) -> dict:
    return (await client.get("/api/account", headers=bearer(token))).json()


async def test_a_new_recovery_key_replaces_the_old_one(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    new_key = b64(32)

    assert answer(await replace_key(client, keys, token, new_key, auth_key=b64(32))) == (401, "invalid_credentials")
    assert answer(await recovery_start(client, keys.email, new_key)) == (401, "recovery_failed")
    assert (await replace_key(client, keys, token, new_key)).status_code == 204

    assert answer(await recovery_start(client, keys.email, keys.recovery_auth_key)) == (401, "recovery_failed")
    started = await recovery_start(client, keys.email, new_key)
    assert started.status_code == 200
    assert started.json()["vault_id"] == keys.vault_id and started.json()["wrap_rk"] != keys.wrap_rk
    assert message_to(mail, keys.email, "recovery key was replaced")
    assert await entries("recovery_key_replaced") == 1 and await entries("account_change_refused") == 1


def recovery_start(client, email: str, key: str):
    return client.post("/api/account/recovery/start", json={"email": email, "recovery_auth_key": key}, headers=H)


async def test_account_changes_need_the_two_factor_code(client, mail, monkeypatch):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    phone = await turn_on(client, token, monkeypatch)
    for path, body in (
        ("/api/account/recovery-key", {"recovery_auth_key": b64(32), "wrap_rk": sealed()}),
        ("/api/account/email", {"email": "new@example.test"}),
        ("/api/account/delete", {}),
    ):
        proof = {"auth_key": keys.auth_key, **body}
        assert answer(await client.post(path, json=proof, headers=bearer(token))) == (401, "totp_required"), path
        wrong = {**proof, "totp_code": phone.wrong()}
        assert answer(await client.post(path, json=wrong, headers=bearer(token))) == (401, "invalid_credentials"), path
    assert (await replace_key(client, keys, token, b64(32), totp_code=phone.next())).status_code == 204
    replayed = await request_address(client, keys, token, "new@example.test", totp_code=phone.code())
    assert answer(replayed) == (401, "invalid_credentials")


async def test_wrong_proofs_count_against_the_accounts_limit(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    codes = [(await replace_key(client, keys, token, b64(32), auth_key=b64(32))).status_code for _ in range(11)]
    assert codes == [401] * 10 + [429]


async def test_a_recovery_that_waits_on_a_new_recovery_key_needs_the_new_one(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)

    race = await in_order(
        LOCK_ACCOUNT,
        {"e": keys.email},
        lambda: replace_key(client, keys, token, b64(32)),
        recovery(client, keys, device("New laptop")),
    )

    assert [answer(a) for a in race.answers] == [(204, None), (401, "recovery_failed")], race
    assert race.queued, race


async def test_a_new_address_takes_effect_only_when_its_link_is_confirmed(client, mail):  # noqa: F811
    keys = Keys("old@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)

    assert (await request_address(client, keys, token, "New@Example.test")).status_code == 204
    assert "new@example.test" in message_to(mail, keys.email, "was requested").body
    link = link_from(message_to(mail, "new@example.test", "Confirm your new"), "email")
    assert (await view(client, token))["pending_email"] == "new@example.test"

    page = await client.get(link)
    assert page.status_code == 200 and 'method="post"' in page.text
    assert (await view(client, token))["email"] == keys.email, "opening the link changes nothing"
    assert await salt_of(client, keys.email) == keys.kdf["salt"]
    assert await salt_of(client, "new@example.test") == accounts.fake_salt("new@example.test")

    assert (await client.post(link)).status_code == 200
    after = await view(client, token)
    assert (after["email"], after["email_verified"], after["pending_email"]) == ("new@example.test", True, None)
    assert await salt_of(client, "new@example.test") == keys.kdf["salt"]
    assert await salt_of(client, keys.email) == accounts.fake_salt(keys.email)
    assert "new@example.test" in message_to(mail, keys.email, "was changed").body
    assert (await client.post(link)).status_code == 410, "the link works once"

    assert answer(await signin(client, keys)()) == (401, "invalid_credentials")
    keys.email = "new@example.test"
    assert (await signin(client, keys)()).status_code == 202


async def test_an_address_with_an_account_is_refused_only_to_who_reads_its_mail(client, mail):  # noqa: F811
    keys, other = Keys("user@example.test"), Keys("other@example.test")
    token = await register(client, keys)
    await register(client, other)
    assert answer(await request_address(client, keys, token, "not an address")) == (422, "invalid_email")
    assert answer(await request_address(client, keys, token, "User@example.test")) == (409, "email_taken")

    taken = await request_address(client, keys, token, "Other@example.test")
    free = await request_address(client, keys, token, "free@example.test")
    assert answer(taken) == answer(free) == (204, None), "the answer does not tell who has an account"

    assert answer(await request_address(client, keys, token, "Other@example.test")) == (204, None)
    refused = await client.post(link_from(message_to(mail, "other@example.test", "Confirm your new"), "email"))
    assert refused.status_code == 409 and "already has a Tildeck account" in refused.text
    assert (await view(client, token))["email"] == keys.email


async def test_an_account_with_the_longest_address_can_still_do_everything(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    long = f"{'a' * 60}@{'b.' * 124}example"
    assert len(long) > 300
    assert (await request_address(client, keys, token, long)).status_code == 204
    assert (await client.post(link_from(message_to(mail, long, "Confirm"), "email"))).status_code == 200
    keys.email = long

    assert answer(await signin(client, keys, auth_key=b64(32))()) == (401, "invalid_credentials")
    assert (await signin(client, keys)()).status_code == 202
    approval = link_from(message_to(mail, long, "new device"), "approve")
    assert (await client.post(approval)).status_code == 200
    assert (await replace_key(client, keys, token, b64(32))).status_code == 204
    deletion = await client.post("/api/account/delete", json={"auth_key": keys.auth_key}, headers=bearer(token))
    assert deletion.status_code == 200


async def test_a_link_that_cannot_be_sent_leaves_the_one_requested_after_it(client, mail, monkeypatch):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    deliver = mail.send

    async def fail_after_a_newer_request(session, message):
        if message.to != "first@example.test":
            return await deliver(session, message)
        assert (await request_address(client, keys, token, "second@example.test")).status_code == 204
        raise OSError("the mail server did not answer")

    monkeypatch.setattr(mail, "send", fail_after_a_newer_request)

    assert answer(await request_address(client, keys, token, "first@example.test")) == (503, "email_unavailable")
    assert (await view(client, token))["pending_email"] == "second@example.test"
    link = link_from(message_to(mail, "second@example.test", "Confirm your new"), "email")
    assert (await client.post(link)).status_code == 200


async def test_two_accounts_confirming_one_address_at_once_give_it_to_the_first(client, mail):  # noqa: F811
    links = []
    for name in ("a", "b"):
        keys = Keys(f"{name}@example.test")
        token = await register(client, keys)
        assert (await request_address(client, keys, token, "wanted@example.test")).status_code == 204
        links.append(link_from(message_to(mail, "wanted@example.test", "Confirm"), "email"))

    race = await in_order(
        "LOCK TABLE accounts IN SHARE MODE", {}, lambda: client.post(links[0]), lambda: client.post(links[1])
    )

    assert sorted(a.status_code for a in race.answers) == [200, 409], race
    async with engine.connect() as conn:
        count = await conn.scalar(text("SELECT count(*) FROM accounts WHERE email = 'wanted@example.test'"))
    assert count == 1


async def test_two_registrations_of_one_address_at_once_create_one_account(client, mail):  # noqa: F811
    def registration():
        return client.post("/api/account/register", json=Keys("user@example.test").register_body(), headers=H)

    race = await in_order("LOCK TABLE accounts IN SHARE MODE", {}, registration, registration)

    assert sorted(answer(a) for a in race.answers) == [(201, None), (409, "email_taken")], race


async def test_a_new_password_or_a_cancel_stops_a_requested_address(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)

    async def requested() -> str:
        assert (await request_address(client, keys, token, "new@example.test")).status_code == 204
        return link_from(message_to(mail, "new@example.test", "Confirm"), "email")

    cancelled = await requested()
    assert (await client.delete("/api/account/email", headers=bearer(token))).status_code == 204
    assert (await client.get(cancelled)).status_code == 410

    replaced = await requested()
    latest = await requested()
    assert (await client.get(replaced)).status_code == 410, "a later request replaces an earlier one"

    new = {"kdf": keys.kdf, "auth_key": b64(32), "wrap_pw": sealed()}
    body = {"auth_key": keys.auth_key, "new": new, "keep_other_devices": True}
    assert (await client.post("/api/account/password", json=body, headers=bearer(token))).status_code == 204
    assert (await client.post(latest)).status_code == 410
    assert await stored(keys.email, "count(*)") == 1


async def test_requests_for_a_new_address_are_limited(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    codes = [(await request_address(client, keys, token, f"n{i}@example.test")).status_code for i in range(6)]
    assert codes == [204] * 5 + [429]


async def test_without_email_only_an_administrator_changes_the_address(panel, client, mail, monkeypatch):  # noqa: F811
    csrf, _ = await set_up(panel, monkeypatch)
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await register(client, Keys("other@example.test"))
    old_link = link_from(message_to(mail, keys.email, "Confirm"), "verify")
    assert (await view(client, token))["email_change_available"] is True

    monkeypatch.delenv("SMTP_HOST")
    assert (await view(client, token))["email_change_available"] is False
    assert answer(await request_address(client, keys, token, "new@example.test")) == (503, "email_unavailable")

    path = f"/api/admin/users/{await stored(keys.email, 'id')}/email"

    async def change(email: str):
        return answer(await panel.put(path, json={"email": email}, headers=csrf))

    assert await change("nonsense") == (422, "invalid_email")
    assert await change("other@example.test") == (409, "email_taken")
    monkeypatch.setenv("SMTP_HOST", "smtp.example.test")
    assert await change("New@example.test") == (204, None)
    after = await view(client, token)
    assert (after["email"], after["email_verified"]) == ("new@example.test", True)
    assert await salt_of(client, "new@example.test") == keys.kdf["salt"]
    assert (await client.get(old_link)).status_code == 410, "links sent to the old address stop working"
    assert message_to(mail, keys.email, "was changed") and message_to(mail, "new@example.test", "was changed")


async def test_a_link_that_cannot_be_sent_leaves_no_change_waiting(client, mail, monkeypatch):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)

    class Broken(mailer.Mailer):
        async def send(self, session, message):
            raise OSError("no route")

    monkeypatch.setattr(app.state, "mailer", Broken())
    assert answer(await request_address(client, keys, token, "new@example.test")) == (503, "email_unavailable")
    assert (await view(client, token))["pending_email"] is None


@pytest.mark.parametrize("approve", [True, False])
async def test_signing_out_the_other_devices_keeps_this_one(client, mail, approve):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    if approve:
        _, phone_token = await collected(client, keys, token)
    waiting = device("Tablet")
    assert (await signin(client, keys, waiting)()).status_code == 202

    res = await client.post("/api/devices/revoke-others", headers=bearer(token))
    assert res.json() == {"count": 2 if approve else 1}
    if approve:
        assert answer(await client.get("/api/account", headers=bearer(phone_token))) == (401, "unauthorized")
    assert [d["status"] for d in (await view(client, token))["devices"]].count("active") == 1
    assert answer(await signin(client, keys, waiting)()) == (409, "device_revoked")
    assert message_to(mail, keys.email, "other devices were signed out")

    again = await client.post("/api/devices/revoke-others", headers=bearer(token))
    assert again.json() == {"count": 0}
    assert await entries("other_devices_revoked") == 1
