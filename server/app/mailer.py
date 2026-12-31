import json
import logging
import smtplib
import ssl
from dataclasses import dataclass
from datetime import datetime
from email.message import EmailMessage
from functools import cache
from pathlib import Path
from zoneinfo import ZoneInfo

from sqlalchemy.ext.asyncio import AsyncSession
from starlette.concurrency import run_in_threadpool

from app import mail_layout, settings_store

logger = logging.getLogger("tildeck.mail")

LOCALES = ("en", "he")
DOWNLOAD_PAGE = "https://github.com/Tildeck/tildeck/releases/latest"
_LOCALE_DIR = Path(__file__).parent / "locales"
# The files are fixed: a locale from a request only picks one of them.
_LOCALE_FILES = {locale: _LOCALE_DIR / f"{locale}.json" for locale in LOCALES}


@cache
def strings(locale: str) -> dict[str, str]:
    return json.loads(_LOCALE_FILES.get(locale, _LOCALE_FILES["en"]).read_text(encoding="utf-8"))


def text(locale: str, key: str, **values: str) -> str:
    return strings(locale)[key].format(**values)


@dataclass(frozen=True)
class Mail:
    to: str
    subject: str
    body: str
    html: str


class Mailer:
    """Sends a rendered message; implementations decide how."""

    async def send(self, session: AsyncSession, mail: Mail) -> None:
        raise NotImplementedError


class MemoryMailer(Mailer):
    """Keeps messages in memory: tests read what would have been sent."""

    def __init__(self) -> None:
        self.sent: list[Mail] = []

    async def send(self, session: AsyncSession, mail: Mail) -> None:
        self.sent.append(mail)


class SmtpMailer(Mailer):
    async def send(self, session: AsyncSession, mail: Mail) -> None:
        smtp = await settings_store.smtp_settings(session)
        await session.commit()
        await run_in_threadpool(_deliver, smtp.values, mail)


def _deliver(values: dict[str, str | None], mail: Mail) -> None:
    message = EmailMessage()
    message["From"] = values["smtp_from"]
    message["To"] = mail.to
    message["Subject"] = mail.subject
    message.set_content(mail.body)
    message.add_alternative(mail.html, subtype="html")
    _, html = message.iter_parts()
    html.add_related(
        mail_layout.LOGO_PNG,
        "image",
        "png",
        cid=f"<{mail_layout.LOGO_CID}>",
        disposition="inline",
        filename="tildeck.png",
    )

    host, port = values["smtp_host"] or "", int(values["smtp_port"] or 587)
    context = ssl.create_default_context()
    if values["smtp_security"] == "tls":
        client: smtplib.SMTP = smtplib.SMTP_SSL(host, port, timeout=20, context=context)
    else:
        client = smtplib.SMTP(host, port, timeout=20)
    with client:
        if values["smtp_security"] == "starttls":
            client.starttls(context=context)
        if values["smtp_username"]:
            client.login(values["smtp_username"], values["smtp_password"])
        client.send_message(message)
    logger.info("Sent %r to %s", mail.subject, mail.to)


async def missing_settings(session: AsyncSession) -> list[str]:
    smtp = (await settings_store.smtp_settings(session)).values
    needed = {
        "smtp_host": smtp["smtp_host"],
        "smtp_from": smtp["smtp_from"],
        "public_url": await settings_store.get_value(session, "public_url"),
    }
    if smtp["smtp_username"]:
        needed["smtp_password"] = smtp["smtp_password"]
    return [key for key, value in needed.items() if not value]


async def email_configured(session: AsyncSession) -> bool:
    return not await missing_settings(session)


async def _shown_time(session: AsyncSession, moment: datetime) -> str:
    zone = await settings_store.get_value(session, "time_zone")
    return moment.astimezone(ZoneInfo(zone)).strftime("%Y-%m-%d %H:%M UTC%:z")


def compose(*, to: str, locale: str, kind: str, values: dict[str, str]) -> Mail:
    words = strings(locale)
    subject = text(locale, f"{kind}_subject", **values)
    labels = {key: words[f"mail_{key}"] for key in ("details", *mail_layout.DETAILS)}
    if "link" in values:
        labels["action"] = words[f"{kind}_action"]
    html = mail_layout.render(locale=locale, heading=subject, body=words[f"{kind}_body"], values=values, labels=labels)
    return Mail(to=to, subject=subject, body=text(locale, f"{kind}_body", **values), html=html)


async def notify(
    mailer: Mailer, session: AsyncSession, *, to: str, locale: str, kind: str, **values: str | datetime
) -> bool:
    if not await email_configured(session):
        return False
    values.setdefault("server", await settings_store.get_value(session, "public_url") or "Tildeck")
    try:
        shown = {
            key: await _shown_time(session, value) if isinstance(value, datetime) else value
            for key, value in values.items()
        }
        await mailer.send(session, compose(to=to, locale=locale, kind=kind, values=shown))
        return True
    except Exception as exc:  # noqa: BLE001
        reason = f"the server refused it with {exc.smtp_code}" if isinstance(exc, smtplib.SMTPDataError) else exc
        logger.error("Could not send a %s message: %s", kind, reason)
        return False
