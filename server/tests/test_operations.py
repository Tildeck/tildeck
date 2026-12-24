"""What an operator relies on: the health page, the release check, startup
refusals, migrations in both directions, and database addresses."""

import asyncio
import secrets
import urllib.error
import uuid
from urllib.parse import quote

import pytest
from alembic import command
from sqlalchemy import text
from sqlalchemy.engine import make_url
from sqlalchemy.ext.asyncio import create_async_engine
from sqlalchemy.pool import NullPool
from starlette.requests import Request

from app import accounts, main, release_check, reset_administrators
from app.config import get_settings
from app.db import engine
from app.migrations_runner import make_config, upgrade_to_head
from app.routers import sync as sync_routes
from tests.test_accounts import mail  # noqa: F401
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


async def test_the_release_check_asks_only_when_it_is_on_and_keeps_the_answer(panel, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    monkeypatch.setenv("APP_VERSION", "1.9.0")
    release_check.releases.forget()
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
        release_check.releases.forget()
        assert (await release())["state"] == state, tag
    release_check.releases.forget()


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
    monkeypatch.setattr(sync_routes, "PULL_BYTES", 200)
    auth = await signed_up(client, mail)
    await push(client, auth, *[live(str(uuid.uuid4()), 1) for _ in range(5)])
    sizes, cursor, more = [], 0, True
    while more:
        page = await pull(client, auth, since=cursor)
        sizes.append(len(page["records"]))
        cursor, more = page["revision"], page["more"]
    assert sizes == [2, 2, 1] and cursor == 5
    monkeypatch.setattr(sync_routes, "PULL_BYTES", 1)
    assert len((await pull(client, auth))["records"]) == 1, "a record over the limit still arrives"


@pytest.fixture
async def spare_database(monkeypatch):
    """An empty database of its own, reached by a user whose password needs escaping in a URL."""
    suffix = secrets.token_hex(6)
    name, user, password = f"spare_{suffix}_test", f"spare_{suffix}", f"p@ss%/:{secrets.token_urlsafe(16)}"
    async with engine.connect() as conn:
        conn = await conn.execution_options(isolation_level="AUTOCOMMIT")
        await conn.execute(text(f"CREATE ROLE {user} LOGIN PASSWORD '{password}'".replace(":", "\\:")))
        await conn.execute(text(f"CREATE DATABASE {name} OWNER {user}"))
    here = make_url(get_settings().DATABASE_URL)
    url = f"postgresql+asyncpg://{user}:{quote(password, safe='')}@{here.host}:{here.port}/{name}"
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


async def test_migrations_run_in_both_directions_and_keep_existing_rows(spare_database):
    def migrate(step, revision: str) -> None:
        step(make_config(), revision)

    await asyncio.to_thread(migrate, command.upgrade, "0006")
    spare = create_async_engine(spare_database, poolclass=NullPool, hide_parameters=True)

    async def run(statement: str):
        async with spare.begin() as conn:
            return await conn.execute(text(statement))

    await run(OLD_ACCOUNT)
    await run("INSERT INTO devices (id, account_id, name, status) VALUES ('d', 'a', 'Laptop', 'active')")
    await run("INSERT INTO email_tokens VALUES ('t', 'verify', 'a', NULL, now(), NULL)")

    await asyncio.to_thread(upgrade_to_head)
    row = (await run("SELECT erase_at, signed_in_at FROM accounts JOIN devices ON account_id = accounts.id")).one()
    assert tuple(row) == (None, None)
    await run("INSERT INTO email_tokens VALUES ('n', 'email', 'a', NULL, now(), NULL, 'new@example.test')")
    await run("UPDATE accounts SET erase_at = now() + interval '1 day'")
    await run(
        "INSERT INTO audit_entries (actor, source, action, entity) VALUES (repeat('a', 333), 'user', 'signin', 'account')"
    )

    await asyncio.to_thread(migrate, command.downgrade, "0006")
    assert (await run("SELECT token_hash FROM email_tokens")).scalars().all() == ["t"]
    assert (await run("SELECT disabled_at IS NOT NULL FROM accounts")).scalar() is True
    assert (await run("SELECT length(actor) FROM audit_entries")).scalar() == 200
    await asyncio.to_thread(upgrade_to_head)
    assert (await run("SELECT count(*) FROM accounts")).scalar() == 1
    await spare.dispose()


async def test_an_operator_who_is_locked_out_gets_a_new_setup(panel, monkeypatch):  # noqa: F811
    await set_up(panel, monkeypatch)
    assert await reset_administrators.reset_administrators() == ["operator"]
    assert (await panel.get("/api/admin/session")).status_code == 401
    assert (await panel.get("/api/admin/setup")).json() == {"needed": True}
    await set_up(panel, monkeypatch)
    log = (await panel.get("/api/admin/activity")).json()["entries"]
    assert any(e["action"] == "administrators_removed" and e["new_value"] == "operator" for e in log)
