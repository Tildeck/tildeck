"""Managed settings: the single read and write path.

Every operator setting is declared once in REGISTRY and is editable in the
admin panel. A set environment variable wins over the database and locks the
field; writes to a locked field are refused. Values are stored encrypted at
rest, secret or not. A secret value never leaves the server through any API,
not even when it comes from the environment: callers see only its state.
"""

import logging
import os
from dataclasses import dataclass
from datetime import timedelta
from email.utils import parseaddr
from urllib.parse import urlparse
from zoneinfo import available_timezones

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app import audit, crypto
from app.accounts import is_email
from app.config import is_placeholder
from app.models import Account, Admin, BackupDestination, Setting

logger = logging.getLogger("tildeck.settings")

REDACTED = "(secret)"

TIME_ZONES = (
    "UTC",
    *sorted(name for name in available_timezones() if "/" in name and not name.startswith("Etc/")),
)


@dataclass(frozen=True)
class SettingSpec:
    key: str
    secret: bool = False
    env_var: str | None = None
    default: str | None = None
    description: str = ""
    kind: str = "text"  # text | choice (one of choices)
    choices: tuple[str, ...] | None = None


REGISTRY: dict[str, SettingSpec] = {
    spec.key: spec
    for spec in (
        SettingSpec(
            key="public_url",
            env_var="PUBLIC_URL",
            description="The https address clients and emails use to reach this server",
        ),
        SettingSpec(
            key="registration_mode",
            env_var="REGISTRATION_MODE",
            default="closed",
            kind="choice",
            choices=("closed", "invite", "open"),
            description="Who may create an account: nobody, invited people, or anyone",
        ),
        SettingSpec(
            key="time_zone",
            env_var="TIME_ZONE",
            default="UTC",
            kind="choice",
            choices=TIME_ZONES,
            description="The time zone of every date and time in the admin panel and in emails",
        ),
        SettingSpec(key="smtp_host", env_var="SMTP_HOST", description="SMTP server host name"),
        SettingSpec(key="smtp_port", env_var="SMTP_PORT", default="587", description="SMTP server port"),
        SettingSpec(
            key="smtp_security",
            env_var="SMTP_SECURITY",
            default="starttls",
            kind="choice",
            choices=("starttls", "tls", "none"),
            description="How the SMTP connection is encrypted; none only for a relay on the same host or a private network",
        ),
        SettingSpec(key="smtp_username", env_var="SMTP_USERNAME", description="SMTP user name"),
        SettingSpec(key="smtp_password", secret=True, env_var="SMTP_PASSWORD", description="SMTP password"),
        SettingSpec(key="smtp_from", env_var="SMTP_FROM", description="Sender address of every email"),
        SettingSpec(
            key="device_idle_days",
            env_var="DEVICE_IDLE_DAYS",
            default="90",
            description="Days a device may stay unused before it must sign in again",
        ),
        SettingSpec(
            key="signin_limit_per_account",
            env_var="SIGNIN_LIMIT_PER_ACCOUNT",
            default="10",
            description="Wrong passwords or recovery keys allowed per account and client address in 15 minutes, "
            "and wrong two-factor codes allowed per account",
        ),
        SettingSpec(
            key="signin_limit_per_address",
            env_var="SIGNIN_LIMIT_PER_ADDRESS",
            default="30",
            description="Account requests allowed per client address in 15 minutes",
        ),
        SettingSpec(
            key="signin_alert_failures",
            env_var="SIGNIN_ALERT_FAILURES",
            default="10",
            description="Wrong passwords or recovery keys for an account in 15 minutes before its owner is emailed",
        ),
        SettingSpec(
            key="signin_alert_codes",
            env_var="SIGNIN_ALERT_CODES",
            default="3",
            description="Wrong two-factor codes with the right password in 15 minutes before the owner is emailed",
        ),
        SettingSpec(
            key="account_deletion_days",
            env_var="ACCOUNT_DELETION_DAYS",
            default="7",
            description="Days before the data of an account its owner deleted is erased; 0 erases it at once",
        ),
        SettingSpec(
            key="require_totp",
            env_var="REQUIRE_TOTP",
            default="off",
            kind="choice",
            choices=("off", "on"),
            description="Whether every account must use two-factor sign-in",
        ),
        SettingSpec(
            key="require_totp_grace_days",
            env_var="REQUIRE_TOTP_GRACE_DAYS",
            default="7",
            description="Days devices already signed in keep syncing after two-factor sign-in becomes required",
        ),
        SettingSpec(
            key="update_check",
            env_var="UPDATE_CHECK",
            default="off",
            kind="choice",
            choices=("off", "on"),
            description="Whether the server asks GitHub if a newer release exists",
        ),
        SettingSpec(
            key="relay_agents",
            env_var="RELAY_AGENTS",
            default="on",
            kind="choice",
            choices=("off", "on"),
            description="Whether users may reach machines through relay agents and this server",
        ),
        SettingSpec(
            key="teams",
            env_var="TEAMS",
            default="on",
            kind="choice",
            choices=("off", "on"),
            description="Whether users may create teams and use shared vaults; off deletes nothing",
        ),
        SettingSpec(
            key="backups",
            env_var="BACKUPS",
            default="on",
            kind="choice",
            choices=("off", "on"),
            description="Whether this server backs up users' vaults to destinations they set; off deletes nothing",
        ),
    )
}


class UnknownSetting(KeyError):
    pass


class SettingLocked(RuntimeError):
    """The value comes from the environment; the panel cannot change it."""


class InvalidSettingValue(ValueError):
    """The value is not acceptable for this setting."""


def _validate_url(key: str, value: str) -> None:
    parsed = urlparse(value)
    if parsed.scheme not in ("https", "http") or not parsed.netloc:
        raise InvalidSettingValue(key)


def _validate_port(key: str, value: str) -> None:
    if not value.isdigit() or not 1 <= int(value) <= 65535:
        raise InvalidSettingValue(key)


def _validate_sender(key: str, value: str) -> None:
    if any(c.isspace() for c in value) or not is_email(parseaddr(value)[1]):
        raise InvalidSettingValue(key)


# Ten years: more is a typo, and a date that far ahead overflows.
MAX_IDLE_DAYS = 3650


def _validate_positive_int(key: str, value: str) -> None:
    if not value.isdigit() or int(value) < 1:
        raise InvalidSettingValue(key)


MAX_GRACE_DAYS = 365


def _validate_grace_days(key: str, value: str) -> None:
    if not value.isascii() or not value.isdigit() or int(value) > MAX_GRACE_DAYS:
        raise InvalidSettingValue(key)


def _validate_idle_days(key: str, value: str) -> None:
    _validate_positive_int(key, value)
    if int(value) > MAX_IDLE_DAYS:
        raise InvalidSettingValue(key)


VALIDATORS = {
    "public_url": _validate_url,
    "smtp_port": _validate_port,
    "smtp_from": _validate_sender,
    "device_idle_days": _validate_idle_days,
    "account_deletion_days": _validate_grace_days,
    "require_totp_grace_days": _validate_grace_days,
    "signin_limit_per_account": _validate_positive_int,
    "signin_limit_per_address": _validate_positive_int,
    "signin_alert_failures": _validate_positive_int,
    "signin_alert_codes": _validate_positive_int,
}


def _spec(key: str) -> SettingSpec:
    try:
        return REGISTRY[key]
    except KeyError:
        raise UnknownSetting(key) from None


def _validate(spec: SettingSpec, value: str) -> None:
    if spec.choices is not None and value not in spec.choices:
        raise InvalidSettingValue(spec.key)
    validator = VALIDATORS.get(spec.key)
    if validator is not None:
        validator(spec.key, value)


def invalid_environment() -> list[str]:
    invalid = []
    for spec in REGISTRY.values():
        value = env_value(spec)
        if value is None:
            continue
        if spec.secret and is_placeholder(value):
            invalid.append(f"{spec.env_var} (still a placeholder)")
            continue
        try:
            _validate(spec, value)
        except InvalidSettingValue:
            invalid.append(spec.env_var)
    return invalid


def env_value(spec: SettingSpec) -> str | None:
    if spec.env_var:
        raw = os.environ.get(spec.env_var, "").strip()
        if raw:
            return raw
    return None


async def get_value(session: AsyncSession, key: str) -> str | None:
    """The effective value: environment, then database, then default."""
    spec = _spec(key)
    from_env = env_value(spec)
    if from_env is not None:
        return from_env
    row = await session.get(Setting, key)
    if row is not None:
        return crypto.decrypt(row.value_encrypted)
    return spec.default


SMTP_DESTINATION = ("smtp_host", "smtp_port", "smtp_security")
SMTP_KEYS = (*SMTP_DESTINATION, "smtp_username", "smtp_password", "smtp_from")


@dataclass(frozen=True)
class SmtpSettings:
    values: dict[str, str | None]
    environment_password_withheld: bool


async def smtp_settings(session: AsyncSession) -> SmtpSettings:
    stored = dict(
        (await session.execute(select(Setting.key, Setting.value_encrypted).where(Setting.key.in_(SMTP_KEYS)))).all()
    )
    from_env = {key: env_value(REGISTRY[key]) for key in SMTP_KEYS}
    values = {
        key: from_env[key] or (crypto.decrypt(stored[key]) if key in stored else REGISTRY[key].default)
        for key in SMTP_KEYS
    }
    withheld = from_env["smtp_password"] is not None and any(
        key in stored and from_env[key] is None for key in SMTP_DESTINATION
    )
    if withheld:
        values["smtp_password"] = None
    return SmtpSettings(values, withheld)


def smtp_password_must_be_sent_again(before: SmtpSettings, after: SmtpSettings) -> bool:
    if before.values["smtp_password"] is None or env_value(REGISTRY["smtp_password"]) is not None:
        return False
    moved = {key for key in SMTP_DESTINATION if before.values[key] != after.values[key]}
    if not after.values["smtp_host"]:
        moved.discard("smtp_host")
    return bool(moved)


async def get_days(session: AsyncSession, key: str) -> timedelta:
    value = await get_value(session, key)
    return timedelta(days=int(value or REGISTRY[key].default))


async def set_value(session: AsyncSession, key: str, value: str, *, actor: str, source: str = "user") -> None:
    spec = _spec(key)
    if env_value(spec) is not None:
        raise SettingLocked(key)
    if value:
        _validate(spec, value)
    row = await session.get(Setting, key)
    old_plain = None if row is None else crypto.decrypt(row.value_encrypted)
    if value == (old_plain or ""):
        return
    if not value:
        await session.delete(row)
    elif row is None:
        session.add(Setting(key=key, is_secret=spec.secret, value_encrypted=crypto.encrypt(value), updated_by=actor))
    else:
        row.value_encrypted = crypto.encrypt(value)
        row.updated_by = actor
    audit.record(
        session,
        actor=actor,
        source=source,
        action="setting_changed",
        entity="setting",
        entity_id=key,
        old_value=REDACTED if spec.secret and old_plain is not None else old_plain,
        new_value=REDACTED if spec.secret and value else value or spec.default,
    )


async def describe_all(session: AsyncSession) -> list[dict]:
    """The admin listing. A secret's value never leaves the server, whatever
    its origin: the entry says only whether it is configured and where the
    value comes from."""
    rows = {row.key: row for row in (await session.scalars(select(Setting))).all()}
    described = []
    for spec in REGISTRY.values():
        from_env = env_value(spec)
        stored = rows.get(spec.key)
        if from_env is not None:
            origin = "env"
        elif stored is not None:
            origin = "database"
        else:
            origin = "default"
        entry = {
            "key": spec.key,
            "secret": spec.secret,
            "kind": spec.kind,
            "choices": list(spec.choices) if spec.choices else None,
            "locked": from_env is not None,
            "origin": origin,
            "configured": from_env is not None or stored is not None or spec.default is not None,
            "description": spec.description,
        }
        if not spec.secret:
            entry["value"] = await get_value(session, spec.key)
        described.append(entry)
    return described


async def assert_startup_state(session: AsyncSession) -> None:
    from app.config import get_settings

    stored = [(row.key, row.value_encrypted) for row in (await session.scalars(select(Setting))).all()]
    for name, secret in (
        ("administrators' authenticators", Admin.totp_secret_encrypted),
        ("users' authenticators", Account.totp_secret_encrypted),
        ("backup destinations", BackupDestination.options_encrypted),
    ):
        any_secret = await session.scalar(select(secret).where(secret.is_not(None)).limit(1))
        if any_secret is not None:
            stored.append((name, any_secret))
    broken = []
    for name, value in stored:
        try:
            crypto.decrypt(value)
        except crypto.DecryptionFailed:
            broken.append(name)
    if broken:
        message = (
            "stored values cannot be decrypted with the current CONFIG_ENCRYPTION_KEY: "
            + ", ".join(sorted(broken))
            + ". Restore the original key."
        )
        if get_settings().APP_ENV == "production":
            raise RuntimeError(message)
        logger.error("%s", message)
