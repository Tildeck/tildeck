"""Accounts and devices against a real PostgreSQL (docs/security-model.md,
"Accounts and devices"). Keys here are random stand-ins: the server treats
them as opaque bytes, exactly as it treats the real ones."""

import asyncio
import base64
import json
import os
import re
import secrets
import smtplib
import uuid
from datetime import timedelta
from email import message_from_bytes, policy

import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import text

from app import accounts, clock, mailer
from app.db import engine
from app.main import app
from app.routers import account as account_routes

H = {"Tildeck-Protocol": "1"}


def b64(n: int) -> str:
    return base64.b64encode(secrets.token_bytes(n)).decode()


def sealed() -> dict:
    return {"nonce": b64(24), "ct": b64(48)}


def kdf() -> dict:
    return {"alg": "argon2id13", "ops": 3, "mem": 64 * 1024 * 1024, "salt": b64(16)}


def device(name: str = "Laptop") -> dict:
    return {"id": str(uuid.uuid4()), "name": name}


class Keys:
    """What a client derives and sends for one account."""

    def __init__(self, email: str, locale: str = "en"):
        self.email, self.locale = email, locale
        self.auth_key, self.recovery_auth_key = b64(32), b64(32)
        self.kdf, self.wrap_pw, self.wrap_rk = kdf(), sealed(), sealed()
        self.vault_id = str(uuid.uuid4())
        self.device = device()

    def register_body(self) -> dict:
        return {
            "email": self.email,
            "locale": self.locale,
            "vault_id": self.vault_id,
            "kdf": self.kdf,
            "auth_key": self.auth_key,
            "recovery_auth_key": self.recovery_auth_key,
            "wrap_pw": self.wrap_pw,
            "wrap_rk": self.wrap_rk,
            "device": self.device,
        }


class CountingHasher:
    """The server's Argon2 hasher, noting every hash it verifies against."""

    def __init__(self, real, verified: list):
        self.real, self.verified = real, verified

    def hash(self, key):
        return self.real.hash(key)

    def verify(self, stored, key):
        self.verified.append(stored)
        return self.real.verify(stored, key)


@pytest.fixture
def mail(monkeypatch):
    """Registration open, email configured, messages captured in memory."""
    for var, value in {
        "REGISTRATION_MODE": "open",
        "SMTP_HOST": "smtp.example.test",
        "SMTP_FROM": "tildeck@example.test",
        "PUBLIC_URL": "https://sync.example.test",
    }.items():
        monkeypatch.setenv(var, value)
    memory = mailer.MemoryMailer()
    monkeypatch.setattr(app.state, "mailer", memory)
    return memory


@pytest.fixture(autouse=True)
async def clean():
    account_routes.limiter.reset()
    yield
    async with engine.begin() as conn:
        for table in ("email_tokens", "devices", "accounts"):
            await conn.execute(text(f"DELETE FROM {table}"))


def link_from(message: mailer.Mail, purpose: str) -> str:
    match = re.search(rf"https://sync\.example\.test(/links/{purpose}/\S+)", message.body)
    assert match, f"no {purpose} link in the message"
    return match.group(1)


async def approve(client, target: dict, code: str, token: str):
    return await client.post(f"/api/devices/{target['id']}/approve", json={"code": code}, headers=bearer(token))


async def register(client, keys: Keys) -> str:
    res = await client.post("/api/account/register", json=keys.register_body(), headers=H)
    assert res.status_code == 201, res.status_code
    return res.json()["device_token"]


async def verify(client, mail, keys: Keys) -> None:
    message = next(m for m in mail.sent if m.to == keys.email.lower() and "Confirm" in m.subject)
    link = link_from(message, "verify")
    page = await client.get(link)
    assert page.status_code == 200 and b'method="post"' in page.content
    assert (await client.post(link)).status_code == 200


def bearer(token: str) -> dict:
    return {**H, "Authorization": f"Bearer {token}"}


async def test_the_account_api_needs_the_protocol_header_but_identity_does_not(client, mail):
    res = await client.post("/api/account/prelogin", json={"email": "a@example.test"})
    assert (res.status_code, res.json()) == (400, {"error": "unsupported_protocol"})
    res = await client.post(
        "/api/account/prelogin", json={"email": "a@example.test"}, headers={"Tildeck-Protocol": "2"}
    )
    assert res.json() == {"error": "unsupported_protocol"}
    assert (await client.get("/api/info")).status_code == 200


async def test_prelogin_does_not_reveal_which_addresses_have_accounts(client, mail):
    keys = Keys("known@example.test")
    await register(client, keys)
    known = (await client.post("/api/account/prelogin", json={"email": "KNOWN@example.test"}, headers=H)).json()
    unknown1 = (await client.post("/api/account/prelogin", json={"email": "nobody@example.test"}, headers=H)).json()
    unknown2 = (await client.post("/api/account/prelogin", json={"email": "nobody@example.test"}, headers=H)).json()
    assert known["kdf"]["salt"] == keys.kdf["salt"]
    assert unknown1 == unknown2, "an unknown address always gets the same answer"
    assert known["kdf"].keys() == unknown1["kdf"].keys()
    assert len(base64.b64decode(unknown1["kdf"]["salt"])) == 16


async def test_registration_follows_the_mode_and_needs_email(client, mail, monkeypatch):
    keys = Keys("new@example.test")
    monkeypatch.setenv("REGISTRATION_MODE", "closed")
    assert (await client.post("/api/account/register", json=keys.register_body(), headers=H)).json() == {
        "error": "registration_closed"
    }
    monkeypatch.setenv("REGISTRATION_MODE", "invite")
    assert (await client.post("/api/account/register", json=keys.register_body(), headers=H)).json() == {
        "error": "registration_invite_required"
    }
    monkeypatch.setenv("REGISTRATION_MODE", "open")
    monkeypatch.delenv("SMTP_HOST")
    assert (await client.post("/api/account/register", json=keys.register_body(), headers=H)).json() == {
        "error": "registration_needs_email"
    }


async def test_registration_signs_in_the_device_and_sends_a_verification_link(client, mail):
    keys = Keys("New@Example.test")
    token = await register(client, keys)
    me = (await client.get("/api/account", headers=bearer(token))).json()
    assert me["email"] == "new@example.test"
    assert me["email_verified"] is False
    assert [d["status"] for d in me["devices"]] == ["active"]

    await verify(client, mail, keys)
    assert (await client.get("/api/account", headers=bearer(token))).json()["email_verified"] is True

    # The link works once.
    message = next(m for m in mail.sent if "Confirm" in m.subject)
    assert (await client.get(link_from(message, "verify"))).status_code == 410

    again = await client.post("/api/account/register", json={**keys.register_body(), "device": device()}, headers=H)
    assert (again.status_code, again.json()) == (409, {"error": "email_taken"})


async def test_opening_a_verification_link_does_not_confirm_the_address(client, mail):
    # Mail scanners open links on their own: only the button confirms.
    keys = Keys("new@example.test")
    token = await register(client, keys)
    message = next(m for m in mail.sent if "Confirm" in m.subject)
    for _ in range(2):
        assert (await client.get(link_from(message, "verify"))).status_code == 200
    assert (await client.get("/api/account", headers=bearer(token))).json()["email_verified"] is False


async def test_a_verification_link_expires(client, mail, monkeypatch):
    keys = Keys("late@example.test")
    await register(client, keys)
    later = clock.now() + timedelta(hours=25)
    monkeypatch.setattr(clock, "now", lambda: later)
    message = next(m for m in mail.sent if "Confirm" in m.subject)
    assert (await client.get(link_from(message, "verify"))).status_code == 410


async def test_wrong_credentials_look_the_same_for_known_and_unknown_addresses(client, mail):
    keys = Keys("user@example.test")
    await register(client, keys)
    for email in ("user@example.test", "nobody@example.test"):
        res = await client.post(
            "/api/account/signin", json={"email": email, "auth_key": b64(32), "device": device()}, headers=H
        )
        assert (res.status_code, res.json()) == (401, {"error": "invalid_credentials"})


async def test_a_new_device_waits_for_approval_and_only_it_can_collect_the_vault(client, mail):
    keys = Keys("user@example.test")
    first = await register(client, keys)
    await verify(client, mail, keys)

    phone = device("Phone")
    res = await client.post(
        "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": phone}, headers=H
    )
    assert res.status_code == 202
    pending = res.json()
    assert pending["status"] == "pending" and pending["email_approval"] is True
    assert pending["signed_in"] is None, "a pending device gets no token and no vault key"

    # Before approval: nothing to collect; a wrong claim token is refused.
    claim = {"device_id": phone["id"], "claim_token": pending["claim_token"]}
    assert (await client.post("/api/devices/claim", json=claim, headers=H)).json() == {"error": "device_pending"}
    wrong = {"device_id": phone["id"], "claim_token": secrets.token_urlsafe(32)}
    assert (await client.post("/api/devices/claim", json=wrong, headers=H)).json() == {"error": "invalid_token"}

    # Opening the emailed link only shows a page; a mail scanner cannot approve.
    approve_link = link_from(next(m for m in mail.sent if "new device" in m.subject), "approve")
    page = await client.get(approve_link)
    assert page.status_code == 200 and "Phone" in page.text and "<form" in page.text
    assert (await client.post("/api/devices/claim", json=claim, headers=H)).json() == {"error": "device_pending"}

    typed = {"code": pending["approval_code"]}
    assert (await client.post(approve_link, data=typed)).status_code == 200
    collected = await client.post("/api/devices/claim", json=claim, headers=H)
    assert collected.status_code == 200
    assert collected.json()["vault"]["wrap_pw"] == keys.wrap_pw
    assert collected.json()["vault"]["vault_id"] == keys.vault_id
    assert any("was added" in m.subject for m in mail.sent)

    # The claim token and the link are single use.
    assert (await client.post("/api/devices/claim", json=claim, headers=H)).json() == {"error": "invalid_token"}
    assert (await client.post(approve_link, data=typed)).status_code == 410
    assert (await client.get("/api/account", headers=bearer(first))).status_code == 200


async def test_an_existing_device_approves_and_revokes(client, mail):
    keys = Keys("user@example.test")
    first = await register(client, keys)
    phone = device("Phone")
    pending = (
        await client.post(
            "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": phone}, headers=H
        )
    ).json()
    assert pending["email_approval"] is False, "no approval mail for an unverified address"

    listed = (await client.get("/api/account", headers=bearer(first))).json()["devices"]
    assert {d["status"] for d in listed} == {"active", "pending"}
    assert (await approve(client, phone, pending["approval_code"], first)).status_code == 204
    phone_token = (
        await client.post(
            "/api/devices/claim", json={"device_id": phone["id"], "claim_token": pending["claim_token"]}, headers=H
        )
    ).json()["device_token"]

    # Its id and the key are not enough while its token works: it waits for
    # approval again, and the token stops.
    signin = {"email": keys.email, "auth_key": keys.auth_key, "device": phone}
    again = await client.post("/api/account/signin", json=signin, headers=H)
    assert again.status_code == 202 and again.json()["status"] == "pending"
    assert (await client.get("/api/account", headers=bearer(phone_token))).status_code == 401
    assert (await approve(client, phone, again.json()["approval_code"], first)).status_code == 204
    phone_token = (
        await client.post(
            "/api/devices/claim", json={"device_id": phone["id"], "claim_token": again.json()["claim_token"]}, headers=H
        )
    ).json()["device_token"]

    # Once its token expired from idleness, it signs in again without approval.
    async with engine.begin() as conn:
        await conn.execute(
            text("UPDATE devices SET last_seen_at = now() - interval '91 days' WHERE id = :id"), {"id": phone["id"]}
        )
    again = await client.post("/api/account/signin", json=signin, headers=H)
    assert again.status_code == 200 and again.json()["status"] == "active"
    assert again.json()["signed_in"]["vault"]["wrap_pw"] == keys.wrap_pw
    phone_token = again.json()["signed_in"]["device_token"]

    assert (await client.post(f"/api/devices/{phone['id']}/revoke", headers=bearer(first))).status_code == 204
    assert (await client.get("/api/account", headers=bearer(phone_token))).status_code == 401
    revoked = await client.post(
        "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": phone}, headers=H
    )
    assert revoked.json() == {"error": "device_revoked"}


async def test_an_approval_not_collected_yet_is_not_given_to_another_sign_in(client, mail):
    keys = Keys("user@example.test")
    first = await register(client, keys)
    phone = device("Phone")
    signin = {"email": keys.email, "auth_key": keys.auth_key, "device": phone}

    async def approved(code: str) -> None:
        assert (await approve(client, phone, code, first)).status_code == 204

    async def collect(claim_token: str):
        body = {"device_id": phone["id"], "claim_token": claim_token}
        return await client.post("/api/devices/claim", json=body, headers=H)

    asked = (await client.post("/api/account/signin", json=signin, headers=H)).json()
    await approved(asked["approval_code"])

    again = await client.post("/api/account/signin", json=signin, headers=H)
    assert again.status_code == 202, again.status_code
    assert again.json()["status"] == "pending" and again.json()["signed_in"] is None
    assert (await collect(asked["claim_token"])).json() == {"error": "invalid_token"}
    assert (await collect(again.json()["claim_token"])).json() == {"error": "device_pending"}

    await approved(again.json()["approval_code"])
    collected = await collect(again.json()["claim_token"])
    assert collected.status_code == 200, collected.status_code
    token = collected.json()["device_token"]
    assert (await client.get("/api/account", headers=bearer(token))).status_code == 200


async def test_an_unused_device_must_sign_in_again(client, mail, monkeypatch):
    keys = Keys("idle@example.test")
    token = await register(client, keys)
    later = clock.now() + timedelta(days=91)
    monkeypatch.setattr(clock, "now", lambda: later)
    res = await client.get("/api/account", headers=bearer(token))
    assert (res.status_code, res.json()) == (401, {"error": "token_expired"})
    back = await client.post(
        "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": keys.device}, headers=H
    )
    assert back.status_code == 200


async def test_changing_the_password_signs_out_other_devices(client, mail):
    keys = Keys("user@example.test")
    first = await register(client, keys)
    phone = device("Phone")
    pending = (
        await client.post(
            "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": phone}, headers=H
        )
    ).json()
    await approve(client, phone, pending["approval_code"], first)
    phone_token = (
        await client.post(
            "/api/devices/claim", json={"device_id": phone["id"], "claim_token": pending["claim_token"]}, headers=H
        )
    ).json()["device_token"]

    new = {"kdf": kdf(), "auth_key": b64(32), "wrap_pw": sealed()}
    wrong = await client.post("/api/account/password", json={"auth_key": b64(32), "new": new}, headers=bearer(first))
    assert wrong.json() == {"error": "invalid_credentials"}

    assert (
        await client.post("/api/account/password", json={"auth_key": keys.auth_key, "new": new}, headers=bearer(first))
    ).status_code == 204
    assert (await client.get("/api/account", headers=bearer(first))).status_code == 200
    assert (await client.get("/api/account", headers=bearer(phone_token))).status_code == 401
    assert (await client.post("/api/account/prelogin", json={"email": keys.email}, headers=H)).json()["kdf"][
        "salt"
    ] == new["kdf"]["salt"]
    old = await client.post(
        "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": keys.device}, headers=H
    )
    assert old.json() == {"error": "invalid_credentials"}
    assert any("master password was changed" in m.subject for m in mail.sent)


async def test_the_recovery_key_sets_a_new_password_and_signs_out_every_device(client, mail):
    keys = Keys("user@example.test")
    first = await register(client, keys)
    body = {"email": keys.email, "recovery_auth_key": b64(32)}
    assert (await client.post("/api/account/recovery/start", json=body, headers=H)).json() == {
        "error": "recovery_failed"
    }

    started = await client.post(
        "/api/account/recovery/start", json={**body, "recovery_auth_key": keys.recovery_auth_key}, headers=H
    )
    assert started.json() == {"vault_id": keys.vault_id, "wrap_rk": keys.wrap_rk, "erase_at": None}

    new = {"kdf": kdf(), "auth_key": b64(32), "wrap_pw": sealed()}
    fresh = device("New laptop")
    done = await client.post(
        "/api/account/recovery/complete",
        json={"email": keys.email, "recovery_auth_key": keys.recovery_auth_key, "new": new, "device": fresh},
        headers=H,
    )
    assert done.status_code == 200
    assert done.json()["vault"]["wrap_pw"] == new["wrap_pw"]
    assert (await client.get("/api/account", headers=bearer(first))).status_code == 401
    assert (await client.get("/api/account", headers=bearer(done.json()["device_token"]))).status_code == 200
    assert any("recovery key was used" in m.subject for m in mail.sent)


async def test_repeated_failures_are_rate_limited(client, mail):
    keys = Keys("user@example.test")
    await register(client, keys)
    body = {"email": keys.email, "auth_key": b64(32), "device": device()}
    codes = [(await client.post("/api/account/signin", json=body, headers=H)).status_code for _ in range(11)]
    assert codes[:10] == [401] * 10 and codes[10] == 429
    right = {**body, "auth_key": keys.auth_key}
    assert (await client.post("/api/account/signin", json=right, headers=H)).json() == {"error": "rate_limited"}


def seen_from(address: str) -> dict:
    return {**H, "X-Forwarded-For": address}


def wrong_signin(client, email: str, address: str):
    body = {"email": email, "auth_key": b64(32), "device": device()}
    return client.post("/api/account/signin", json=body, headers=seen_from(address))


def warnings(mail, kind: str) -> list[mailer.Mail]:
    subject = mailer.strings("en")[f"{kind}_subject"]
    return [m for m in mail.sent if m.subject == subject]


@pytest.mark.parametrize("path", ["/api/account/signin", "/api/account/recovery/start"])
async def test_failures_from_another_address_do_not_keep_the_owner_out(client, mail, path):
    keys = Keys("user@example.test")
    token = await register(client, keys)
    wrong = {"email": keys.email, "auth_key": b64(32), "recovery_auth_key": b64(32), "device": device()}
    right = {**wrong, "auth_key": keys.auth_key, "recovery_auth_key": keys.recovery_auth_key}
    stranger = seen_from("203.0.113.9")
    codes = [(await client.post(path, json=wrong, headers=stranger)).status_code for _ in range(11)]
    assert codes == [401] * 10 + [429]
    assert (await client.post(path, json=right, headers=stranger)).status_code == 429

    assert (await client.post("/api/account/signin", json=right, headers=H)).status_code == 202
    assert (await client.post("/api/account/recovery/start", json=right, headers=H)).status_code == 200
    new = {"kdf": keys.kdf, "auth_key": b64(32), "wrap_pw": sealed()}
    change = {"auth_key": keys.auth_key, "new": new}
    assert (await client.post("/api/account/password", json=change, headers=bearer(token))).status_code == 204


async def test_failures_from_all_addresses_together_send_one_email_a_day(client, mail, monkeypatch):
    keys = Keys("user@example.test")
    await register(client, keys)
    await verify(client, mail, keys)
    for i in range(9):
        await wrong_signin(client, keys.email, f"203.0.113.{i}")
    assert not warnings(mail, "signin_failures")
    for i in range(9, 14):
        await wrong_signin(client, keys.email, f"203.0.113.{i}")
    [warning] = warnings(mail, "signin_failures")
    assert warning.to == keys.email and "Two-factor sign-in is off" in warning.body

    tomorrow = clock.now() + timedelta(hours=25)
    monkeypatch.setattr(clock, "now", lambda: tomorrow)
    await asyncio.gather(*(wrong_signin(client, keys.email, f"203.0.113.{i}") for i in range(20, 30)))
    assert len(warnings(mail, "signin_failures")) == 2


async def test_failures_are_reported_only_to_a_confirmed_address_of_an_enabled_account(client, mail, monkeypatch):
    monkeypatch.setenv("SIGNIN_ALERT_FAILURES", "1")
    keys = Keys("user@example.test")
    await register(client, keys)
    await wrong_signin(client, keys.email, "203.0.113.1")
    await wrong_signin(client, "nobody@example.test", "203.0.113.1")
    await verify(client, mail, keys)
    for value, sent in (("now()", 0), ("NULL", 1)):
        async with engine.begin() as conn:
            await conn.execute(text(f"UPDATE accounts SET disabled_at = {value}"))
        await wrong_signin(client, keys.email, "203.0.113.1")
        assert len(warnings(mail, "signin_failures")) == sent


async def test_a_warning_that_was_not_sent_is_tried_again_at_the_next_failure(client, mail, monkeypatch):
    monkeypatch.setenv("SIGNIN_ALERT_FAILURES", "1")
    keys = Keys("user@example.test")
    await register(client, keys)
    await verify(client, mail, keys)

    class Failing:
        async def send(self, _session, _message):
            raise OSError("offline")

    with monkeypatch.context() as broken:
        broken.setattr(app.state, "mailer", Failing())
        assert (await wrong_signin(client, keys.email, "203.0.113.1")).status_code == 401
    with monkeypatch.context() as unset:
        unset.delenv("SMTP_HOST")
        await wrong_signin(client, keys.email, "203.0.113.1")
    assert not warnings(mail, "signin_failures")
    await wrong_signin(client, keys.email, "203.0.113.1")
    assert len(warnings(mail, "signin_failures")) == 1


async def test_the_answer_does_not_wait_for_the_warning(client, mail, monkeypatch):
    monkeypatch.setenv("SIGNIN_ALERT_FAILURES", "1")
    keys = Keys("user@example.test")
    await register(client, keys)
    await verify(client, mail, keys)
    order = []

    class Noting:
        async def send(self, _session, _message):
            order.append("mail")

    async def noting_answers(scope, receive, send):
        async def note(message):
            await send(message)
            if message["type"] == "http.response.body":
                order.append("answer")

        await app(scope, receive, note)

    monkeypatch.setattr(app.state, "mailer", Noting())
    async with AsyncClient(transport=ASGITransport(app=noting_answers), base_url="http://test") as noted:
        assert (await wrong_signin(noted, keys.email, "203.0.113.1")).status_code == 401
    assert order == ["answer", "mail"]


async def test_the_confirmation_email_is_sent_again_only_a_few_times(client, mail):
    keys = Keys("user@example.test")
    token = await register(client, keys)
    path = "/api/account/verify-email/resend"
    answers = [await client.post(path, headers=bearer(token)) for _ in range(6)]
    assert [a.status_code for a in answers] == [204] * 5 + [429]
    assert answers[-1].json() == {"error": "rate_limited"}
    assert len(mail.sent) == 6


async def test_a_confirmation_email_that_the_mail_server_refused_is_not_reported_as_sent(client, mail, monkeypatch):
    keys = Keys("user@example.test")
    token = await register(client, keys)

    class Failing:
        async def send(self, _session, _message):
            raise OSError("offline")

    monkeypatch.setattr(app.state, "mailer", Failing())
    refused = await client.post("/api/account/verify-email/resend", headers=bearer(token))
    assert (refused.status_code, refused.json()) == (503, {"error": "email_unavailable"})


async def test_resends_count_against_the_limit_of_the_address(client, mail, monkeypatch):
    keys = Keys("user@example.test")
    token = await register(client, keys)
    monkeypatch.setenv("SIGNIN_LIMIT_PER_ADDRESS", "2")
    path = "/api/account/verify-email/resend"
    assert [(await client.post(path, headers=bearer(token))).status_code for _ in range(2)] == [204, 429]


async def test_attempts_sent_at_once_cannot_get_past_the_limit(client, mail):
    # Each attempt counts before its key is checked: otherwise all of them
    # pass the limit while the first ones are still being hashed.
    keys = Keys("user@example.test")
    await register(client, keys)
    body = {"email": keys.email, "auth_key": b64(32), "device": device()}
    answers = await asyncio.gather(*(client.post("/api/account/signin", json=body, headers=H) for _ in range(20)))
    codes = sorted(a.status_code for a in answers)
    assert codes == [401] * 10 + [429] * 10


async def test_a_successful_sign_in_is_not_counted_as_a_failure(client, mail):
    keys = Keys("user@example.test")
    await register(client, keys)
    right = {"email": keys.email, "auth_key": keys.auth_key, "device": keys.device}
    for _ in range(12):
        # The device has a live token, so it waits for approval: a right key
        # all the same, never a failure.
        assert (await client.post("/api/account/signin", json=right, headers=H)).status_code == 202


async def test_an_unknown_email_takes_as_long_as_a_wrong_key(client, mail, monkeypatch):
    # The same Argon2 verification runs whether or not the account exists,
    # so timing does not reveal which addresses have accounts.
    verified = []
    monkeypatch.setattr(accounts, "_hasher", CountingHasher(accounts._hasher, verified))
    for path, body in (
        ("/api/account/signin", {"email": "nobody@example.test", "auth_key": b64(32), "device": device()}),
        ("/api/account/recovery/start", {"email": "nobody@example.test", "recovery_auth_key": b64(32)}),
    ):
        verified.clear()
        res = await client.post(path, json=body, headers=H)
        assert res.status_code == 401, res.status_code
        assert len(verified) == 1, path


async def test_the_address_limit_counts_the_address_the_proxy_saw(client, mail, monkeypatch):
    monkeypatch.setenv("SIGNIN_LIMIT_PER_ADDRESS", "3")
    body = {"email": "a@example.test"}

    def prelogin(forwarded: str, c=client):
        return c.post("/api/account/prelogin", json=body, headers={**H, "X-Forwarded-For": forwarded})

    # Behind the proxy (the test client connects from 127.0.0.1): the proxy
    # appends the address it saw; whatever the client wrote before it is not
    # believed, so changing it does not reset the limit.
    codes = [(await prelogin(f"198.51.100.{i}, 203.0.113.5")).status_code for i in range(4)]
    assert codes == [200, 200, 200, 429]
    # Another client behind the same proxy has its own limit.
    assert (await prelogin("203.0.113.6")).status_code == 200

    # A client connecting directly from a public address cannot choose the
    # address it is counted under.
    direct = AsyncClient(transport=ASGITransport(app=app, client=("203.0.113.7", 4000)), base_url="http://test")
    async with direct:
        codes = [(await prelogin(f"198.51.100.{i}", direct)).status_code for i in range(4)]
    assert codes == [200, 200, 200, 429]


async def test_a_waiting_device_may_keep_asking_but_wrong_claim_tokens_are_limited(client, mail):
    keys = Keys("user@example.test")
    await register(client, keys)
    await verify(client, mail, keys)
    phone = device("Phone")
    res = await client.post(
        "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": phone}, headers=H
    )
    claim = {"device_id": phone["id"], "claim_token": res.json()["claim_token"]}
    for _ in range(40):
        assert (await client.post("/api/devices/claim", json=claim, headers=H)).json() == {"error": "device_pending"}

    wrong = {"device_id": phone["id"], "claim_token": secrets.token_urlsafe(32)}
    codes = [(await client.post("/api/devices/claim", json=wrong, headers=H)).status_code for _ in range(31)]
    assert codes[0] == 401 and codes[-1] == 429


async def test_a_disabled_account_cannot_collect_an_approved_device(client, mail):
    keys = Keys("user@example.test")
    await register(client, keys)
    phone = device("Phone")
    res = await client.post(
        "/api/account/signin", json={"email": keys.email, "auth_key": keys.auth_key, "device": phone}, headers=H
    )
    claim = {"device_id": phone["id"], "claim_token": res.json()["claim_token"]}
    async with engine.begin() as conn:
        await conn.execute(text("UPDATE devices SET status = 'active' WHERE id = :id"), {"id": phone["id"]})
        await conn.execute(text("UPDATE accounts SET disabled_at = now()"))
    res = await client.post("/api/devices/claim", json=claim, headers=H)
    assert (res.status_code, res.json()) == (403, {"error": "account_disabled"})


async def test_bodies_over_the_cap_are_refused_before_they_are_read(client):
    big = b"x" * (128 * 1024 + 1)
    declared = await client.post("/api/account/prelogin", content=big, headers=H)
    assert (declared.status_code, declared.json()) == (413, {"error": "invalid_request"})

    async def chunks():
        for _ in range(3):
            yield b"x" * (64 * 1024)

    streamed = await client.post("/api/account/prelogin", content=chunks(), headers=H)
    assert (streamed.status_code, streamed.json()) == (413, {"error": "invalid_request"})

    # A sync push may be larger: it carries records.
    push = await client.post("/api/sync/records", content=big, headers=H)
    assert push.status_code == 401


def test_email_link_tokens_stay_out_of_the_access_log():
    import logging

    # Link tokens are URL-safe and may hold a hyphen: this one always does.
    token = f"{secrets.token_hex(8)}-{secrets.token_hex(8)}"
    record = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        '%s - "%s %s HTTP/%s" %d',
        ("203.0.113.5:4000", "POST", f"/links/approve/{token}?x=1", "1.1", 200),
        None,
    )
    for f in logging.getLogger("uvicorn.access").filters:
        f.filter(record)
    line = record.getMessage()
    assert token not in line and "/links/approve/***?x=1" in line


async def test_email_follows_the_account_language_and_never_carries_keys(client, mail):
    keys = Keys("hebrew@example.test", locale="he")
    await register(client, keys)
    he = json.loads(open(os.path.join(os.path.dirname(mailer.__file__), "locales", "he.json"), encoding="utf-8").read())
    message = mail.sent[-1]
    assert message.subject == he["verify_subject"]
    for secret in [keys.auth_key, keys.recovery_auth_key, keys.wrap_pw["ct"], keys.wrap_rk["ct"], keys.kdf["salt"]]:
        assert all(secret not in m.body + m.html + m.subject for m in mail.sent)


async def test_mail_goes_out_over_smtp(client, mail, monkeypatch):
    from aiosmtpd.controller import Controller

    class Collect:
        def __init__(self):
            self.messages = []

        async def handle_DATA(self, server, session, envelope):
            self.messages.append(envelope)
            return "250 OK"

    handler = Collect()
    import socket

    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    controller = Controller(handler, hostname="127.0.0.1", port=port)
    controller.start()
    try:
        monkeypatch.setenv("SMTP_HOST", "127.0.0.1")
        monkeypatch.setenv("SMTP_PORT", str(port))
        monkeypatch.setenv("SMTP_SECURITY", "none")
        monkeypatch.setattr(app.state, "mailer", mailer.SmtpMailer())
        await register(client, Keys("smtp@example.test"))
        assert len(handler.messages) == 1
        envelope = handler.messages[0]
        assert envelope.rcpt_tos == ["smtp@example.test"]
        message = message_from_bytes(envelope.content, policy=policy.default)
        assert "/links/verify/" in message.get_body(("plain",)).get_content()
        page = message.get_body(("html",))
        assert "/links/verify/" in page.get_content()
        [logo] = [part for part in message.walk() if part.get_content_type() == "image/png"]
        assert f"cid:{logo['Content-ID'].strip('<>')}" in page.get_content()
    finally:
        controller.stop()


async def test_a_refusal_that_quotes_the_message_leaves_its_link_out_of_the_log(client, mail, monkeypatch, caplog):
    class Quoting:
        async def send(self, _session, message):
            raise smtplib.SMTPDataError(554, message.body.encode())

    monkeypatch.setattr(app.state, "mailer", Quoting())
    await register(client, Keys("quoted@example.test"))
    assert "Could not send a verify message" in caplog.text and "554" in caplog.text
    assert "/links/" not in caplog.text


async def test_a_malformed_request_gets_the_stable_error_body(client, mail):
    res = await client.post("/api/account/signin", json={"email": "a@example.test"}, headers=H)
    assert (res.status_code, res.json()) == (422, {"error": "invalid_request"})
    bad_key = {"email": "a@example.test", "auth_key": b64(8)[:5], "device": device()}
    assert (await client.post("/api/account/signin", json=bad_key, headers=H)).json() == {"error": "invalid_request"}


async def test_a_text_with_many_commas_is_not_taken_for_many_values(client):
    commas = 2000 * 5
    answered = await client.post("/api/account/prelogin", json={"email": "a" + "," * commas}, headers=H)
    assert answered.status_code == 422


@pytest.mark.parametrize("path", ["/api/account/prelogin", "/api/sync/records"])
async def test_nested_lists_are_refused_before_they_are_parsed(client, mail, path):
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    nested = 200_000 if path.startswith("/api/sync/") else 15_000
    refused = await client.post(path, content=b"[" * nested + b"]" * nested + b"," * nested, headers=bearer(token))
    assert (refused.status_code, refused.json()) == (413, {"error": "invalid_request"})
