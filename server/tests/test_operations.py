import asyncio
import secrets
import urllib.error
import uuid
from urllib.parse import quote

import pytest
from alembic import command
from sqlalchemy import select, text, update
from sqlalchemy.engine import make_url
from sqlalchemy.ext.asyncio import create_async_engine
from sqlalchemy.pool import NullPool
from starlette.requests import Request

from app import accounts, admins, crypto, mailer, main, release_check, reset_administrators, settings_store
from app.config import Settings, get_settings
from app.db import async_session, engine
from app.migrations_runner import make_config, upgrade_to_head
from app.models import Account, AuditEntry
from app.routers import sync as sync_routes
from tests.test_accounts import Keys, mail, register  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_sync import live, pull, push, signed_up


async def test_health_says_what_is_missing(panel, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    health = (await panel.get("/api/admin/health")).json()
    assert health["email_missing"] == ["smtp_host", "smtp_from", "public_url"]
    assert (health["public_url"], health["public_url_https"]) == (None, False)
    assert health["release"] == {"state": "off", "latest": None}

    for var, value in {"SMTP_HOST": "smtp.test", "SMTP_FROM": "a@b.test", "PUBLIC_URL": "http://sync.test"}.items():
        monkeypatch.setenv(var, value)
    health = (await panel.get("/api/admin/health")).json()
    assert (health["email_missing"], health["public_url_https"]) == ([], False)
    monkeypatch.setenv("PUBLIC_URL", "https://sync.test")
    assert (await panel.get("/api/admin/health")).json()["public_url_https"] is True


async def test_a_mail_user_name_needs_its_password(panel, session, mail, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    monkeypatch.setenv("SMTP_USERNAME", "tildeck")
    message = {"to": "a@example.test", "locale": "en", "kind": "account_restored"}
    assert (await panel.get("/api/admin/health")).json()["email_missing"] == ["smtp_password"]
    assert await mailer.email_configured(session) is False
    assert await mailer.notify(mail, session, **message) is False and not mail.sent

    monkeypatch.setenv("SMTP_PASSWORD", secrets.token_urlsafe(24))
    assert (await panel.get("/api/admin/health")).json()["email_missing"] == []
    assert await mailer.notify(mail, session, **message) is True
    monkeypatch.delenv("SMTP_USERNAME")
    monkeypatch.delenv("SMTP_PASSWORD")
    assert await mailer.email_configured(session) is True, "a relay may need no sign-in"


async def test_the_release_check_asks_only_when_it_is_on_and_keeps_the_answer(panel, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    monkeypatch.setenv("APP_VERSION", "1.9.0")
    monkeypatch.setattr(release_check, "releases", release_check.ReleaseCheck())
    asked = []
    answers = {"tag": "v1.10.0"}

    def fetch():
        asked.append(1)
        if isinstance(answers["tag"], Exception):
            raise answers["tag"]
        return answers["tag"]

    monkeypatch.setattr(release_check, "_fetch", fetch)

    async def release() -> dict:
        return (await panel.get("/api/admin/health")).json()["release"]

    assert (await release())["state"] == "off" and not asked
    monkeypatch.setenv("UPDATE_CHECK", "on")
    assert await release() == {"state": "newer", "latest": "1.10.0"}
    assert await release() == {"state": "newer", "latest": "1.10.0"} and len(asked) == 1

    for tag, state in (("v1.9.0", "current"), (None, "current"), (OSError("offline"), "unknown"), ("x", "unknown")):
        answers["tag"] = tag
        monkeypatch.setattr(release_check, "releases", release_check.ReleaseCheck())
        assert (await release())["state"] == state, tag


def test_no_release_yet_is_not_a_failure(monkeypatch):
    def missing(request, timeout):
        raise urllib.error.HTTPError(request.full_url, 404, "Not Found", {}, None)

    monkeypatch.setattr(release_check.urllib.request, "urlopen", missing)
    assert release_check._fetch() is None


def test_a_setting_with_a_value_it_does_not_accept_stops_the_start(monkeypatch):
    monkeypatch.setenv("REQUIRE_TOTP", "true")
    monkeypatch.setenv("DEVICE_IDLE_DAYS", "ninety")
    with pytest.raises(RuntimeError, match="DEVICE_IDLE_DAYS, REQUIRE_TOTP"):
        main.assert_startup_config()
    monkeypatch.setenv("REQUIRE_TOTP", "on")
    monkeypatch.setenv("DEVICE_IDLE_DAYS", "90")
    main.assert_startup_config()


def test_a_placeholder_left_in_a_secret_setting_stops_the_start(monkeypatch):
    main.assert_startup_config()
    monkeypatch.setenv("SMTP_PASSWORD", "change-me")
    with pytest.raises(RuntimeError, match=r"SMTP_PASSWORD \(still a placeholder\)"):
        main.assert_startup_config()
    monkeypatch.setenv("SMTP_PASSWORD", secrets.token_urlsafe(24))
    main.assert_startup_config()


def test_a_placeholder_database_password_stops_a_production_start(monkeypatch):
    def problems() -> list[str]:
        return [p for p in Settings().production_problems() if p.startswith("POSTGRES_PASSWORD")]

    monkeypatch.setenv("POSTGRES_PASSWORD", "change-me")
    assert problems() == ["POSTGRES_PASSWORD is a placeholder"]
    monkeypatch.setenv("POSTGRES_PASSWORD", secrets.token_urlsafe(24))
    assert not problems()
    monkeypatch.delenv("POSTGRES_PASSWORD")
    assert not problems(), "a server with its own PostgreSQL has none"


@pytest.mark.parametrize("holder", ["setting", "administrator", "account"])
async def test_another_encryption_key_stops_a_production_start(client, mail, monkeypatch, holder):  # noqa: F811
    await register(client, Keys("user@example.test"))
    async with async_session() as session:
        if holder == "setting":
            await settings_store.set_value(session, "smtp_port", "465", actor="admin@test")
        elif holder == "administrator":
            session.add(admins.new_admin("operator", "h", secrets.token_hex(16), 0))
        else:
            await session.execute(update(Account).values(totp_secret_encrypted=crypto.encrypt(secrets.token_hex(16))))
        await session.commit()
        monkeypatch.setattr(get_settings(), "APP_ENV", "production")
        await settings_store.assert_startup_state(session)
        monkeypatch.setattr(get_settings(), "CONFIG_ENCRYPTION_KEY", secrets.token_hex(32))
        with pytest.raises(RuntimeError, match="CONFIG_ENCRYPTION_KEY"):
            await settings_store.assert_startup_state(session)


def _request_from(host: str) -> Request:
    return Request({"type": "http", "client": (host, 4000), "headers": []})


def test_an_ipv6_client_is_counted_by_its_network():
    first, second, other = "2001:db8:1:2::1", "2001:db8:1:2:ffff::9", "2001:db8:1:3::1"
    assert accounts.client_address(_request_from(first)) == accounts.client_address(_request_from(second))
    assert accounts.client_address(_request_from(first)) != accounts.client_address(_request_from(other))
    assert accounts.client_address(_request_from("203.0.113.7")) == "203.0.113.7"


def test_counters_of_clients_that_went_away_are_forgotten(monkeypatch):
    limiter = accounts.RateLimiter()
    now = [1000.0]
    monkeypatch.setattr(accounts.time, "monotonic", lambda: now[0])
    limiter.hit("old")
    now[0] += limiter.WINDOW + 1
    limiter.hit("new")
    limiter.forget_idle()
    assert list(limiter._events) == ["new"]


async def test_a_pull_stays_small_even_with_large_records(client, mail, monkeypatch):  # noqa: F811
    monkeypatch.setattr(sync_routes, "ANSWER_BYTES", 200)
    auth = await signed_up(client, mail)
    await push(client, auth, *[live(str(uuid.uuid4()), 1) for _ in range(5)])
    sizes, cursor, more = [], 0, True
    while more:
        page = await pull(client, auth, since=cursor)
        sizes.append(len(page["records"]))
        cursor, more = page["revision"], page["more"]
    assert sizes == [2, 2, 1] and cursor == 5
    monkeypatch.setattr(sync_routes, "ANSWER_BYTES", 1)
    assert len((await pull(client, auth))["records"]) == 1, "a record over the limit still arrives"


async def test_refused_changes_are_answered_a_part_at_a_time(client, mail, monkeypatch):  # noqa: F811
    monkeypatch.setattr(sync_routes, "ANSWER_BYTES", 200)
    auth = await signed_up(client, mail)
    ids = [str(uuid.uuid4()) for _ in range(5)]
    await push(client, auth, *[live(i, 1) for i in ids])
    new, waiting, answered = str(uuid.uuid4()), list(ids), []
    while waiting:
        body = await push(client, auth, *[live(i, 1) for i in waiting], *([live(new, 1)] if not answered else []))
        assert [a["id"] for a in body["accepted"]] == ([new] if not answered else [])
        assert all(c["current"]["ct"] and c["current"]["version"] == 1 for c in body["conflicts"])
        answered.append([c["id"] for c in body["conflicts"]])
        waiting = [i for i in waiting if i not in answered[-1]]
    assert [len(a) for a in answered] == [2, 2, 1]


@pytest.fixture
async def spare_database(monkeypatch):
    suffix = secrets.token_hex(6)
    name, user, password_to_escape_in_a_url = (
        f"spare_{suffix}_test",
        f"spare_{suffix}",
        f"p@ss%/:{secrets.token_urlsafe(16)}",
    )
    async with engine.connect() as conn:
        conn = await conn.execution_options(isolation_level="AUTOCOMMIT")
        await conn.execute(
            text(f"CREATE ROLE {user} LOGIN PASSWORD '{password_to_escape_in_a_url}'".replace(":", "\\:"))
        )
        await conn.execute(text(f"CREATE DATABASE {name} OWNER {user}"))
    here = make_url(get_settings().DATABASE_URL)
    url = f"postgresql+asyncpg://{user}:{quote(password_to_escape_in_a_url, safe='')}@{here.host}:{here.port}/{name}"
    monkeypatch.setenv("DATABASE_URL", url)
    get_settings.cache_clear()
    yield url
    monkeypatch.undo()
    get_settings.cache_clear()
    async with engine.connect() as conn:
        conn = await conn.execution_options(isolation_level="AUTOCOMMIT")
        await conn.execute(text(f"DROP DATABASE {name} WITH (FORCE)"))
        await conn.execute(text(f"DROP ROLE {user}"))


OLD_ACCOUNT = """INSERT INTO accounts (id, email, locale, vault_id, kdf_ops, kdf_mem, kdf_salt, auth_key_hash,
    recovery_auth_hash, wrap_pw, wrap_rk, revision) VALUES ('a', 'old@example.test', 'en', 'v', 3, 67108864, 's', 'h',
    'h', '{}', '{}', 0)"""


async def test_a_migration_keeps_existing_rows_and_refuses_to_go_back(spare_database):
    def migrate(step, revision: str) -> None:
        step(make_config(), revision)

    await asyncio.to_thread(migrate, command.upgrade, "0006")
    spare = create_async_engine(spare_database, poolclass=NullPool, hide_parameters=True)

    async def run(statement: str):
        async with spare.begin() as conn:
            return await conn.execute(text(statement))

    await run(OLD_ACCOUNT)
    await run("INSERT INTO devices (id, account_id, name, status) VALUES ('d', 'a', 'Laptop', 'active')")

    await asyncio.to_thread(upgrade_to_head)
    row = (await run("SELECT erase_at, signed_in_at FROM accounts JOIN devices ON account_id = accounts.id")).one()
    assert tuple(row) == (None, None)
    await run(
        "INSERT INTO audit_entries (actor, source, action, entity) VALUES (repeat('a', 333), 'user', 'signin', 'account')"
    )

    with pytest.raises(NotImplementedError, match="restore the backup"):
        await asyncio.to_thread(migrate, command.downgrade, "0006")
    assert (await run("SELECT length(actor) FROM audit_entries")).scalar() == 333
    assert (await run("SELECT version_num FROM alembic_version")).scalar() == "0008"
    await spare.dispose()


async def test_an_operator_who_is_locked_out_gets_a_new_setup(panel, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    assert await reset_administrators.reset_administrators() == ["operator"]
    assert (await panel.get("/api/admin/session")).status_code == 401
    assert (await panel.get("/api/admin/setup")).json() == {"needed": True}
    await set_up(panel, monkeypatch)
    log = (await panel.get("/api/admin/activity")).json()["entries"]
    assert any(e["action"] == "administrators_removed" and e["new_value"] == "operator" for e in log)


async def test_a_lost_encryption_key_removes_only_what_it_encrypted(panel, session, mail, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    await settings_store.set_value(session, "device_idle_days", "60", actor="operator")
    auth = await signed_up(panel, mail)
    account = (await session.scalars(select(Account))).one()
    account.totp_secret_encrypted, account.totp_last_step = crypto.encrypt("secret"), 7
    await session.commit()
    monkeypatch.setattr(get_settings(), "CONFIG_ENCRYPTION_KEY", secrets.token_hex(32))
    monkeypatch.setattr(get_settings(), "APP_ENV", "production")
    with pytest.raises(RuntimeError, match="device_idle_days"):
        await settings_store.assert_startup_state(session)

    assert await reset_administrators.reset_administrators(encryption_key_lost=True) == ["operator"]
    session.expire_all()
    await settings_store.assert_startup_state(session)
    account = (await session.scalars(select(Account))).one()
    assert (account.totp_secret_encrypted, account.totp_last_step) == (None, None)
    assert (await panel.get("/api/account", headers=auth)).status_code == 200, "devices stay signed in"
    log = {(e.action, e.new_value) for e in (await session.scalars(select(AuditEntry))).all()}
    assert {("settings_removed", "device_idle_days"), ("totp_disabled", account.email)} <= log
