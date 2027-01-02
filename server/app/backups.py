import asyncio
import hashlib
import json
import logging
from collections.abc import AsyncIterator
from contextlib import suppress
from dataclasses import dataclass
from datetime import datetime, timedelta

from fastapi import FastAPI
from sqlalchemy import String, cast, func, select, update
from sqlalchemy import delete as delete_rows
from sqlalchemy.ext.asyncio import AsyncSession

from app import accounts, clock, crypto, destinations, settings_store
from app.db import async_session
from app.destinations import DestinationFailed, DestinationOptions
from app.mailer import Mailer, notify
from app.models import Account, BackupDestination, BackupFile, Record
from app.protocol import ApiError, ErrorCode

logger = logging.getLogger("tildeck.backups")

FORMAT = "tildeck-backup"
FORMAT_VERSION = 1
BACKUP_EVERY = timedelta(days=1)
RETRY_AFTER = timedelta(hours=1)
ALERT_AFTER = timedelta(days=2)
ALERTS_EVERY_SECONDS = 10 * 60
IDLE_SECONDS = 30
RECHECK_SECONDS = 15
TRANSFER_SECONDS = 15 * 60
CLEANING_SECONDS = 60
LEFTOVER_SECONDS = 30
RECORDS_AT_ONCE = 20

changed = asyncio.Event()


async def is_on(session: AsyncSession) -> bool:
    return await settings_store.get_value(session, "backups") == "on"


async def refuse_when_off(session: AsyncSession) -> None:
    if not await is_on(session):
        raise ApiError(403, ErrorCode.backups_disabled)


def sealed(options: DestinationOptions) -> str:
    return crypto.encrypt(options.model_dump_json(exclude_none=True))


def options_of(destination: BackupDestination) -> DestinationOptions:
    return DestinationOptions.model_validate_json(crypto.decrypt(destination.options_encrypted))


def wrap_hash(account: Account) -> str:
    return hashlib.sha256(account.wrap_pw.encode()).hexdigest()


def file_name(moment: datetime) -> str:
    return f"tildeck-{moment:%Y%m%dT%H%M%SZ}-{accounts.new_id()}.json"


@dataclass(frozen=True)
class VaultFile:
    size: int
    revision: int
    wrap_hash: str
    pieces: AsyncIterator[bytes]


_LIVE = (Record.deleted.is_(False), Record.ct.is_not(None), Record.nonce.is_not(None))
_RECORD = '{{"id":"{}","version":{},"nonce":"{}","ct":"{}"}}'
_RECORD_FRAME = len(_RECORD.format("", "", "", ""))


async def vault_file(session: AsyncSession, account_id: str) -> VaultFile:
    await session.connection(execution_options={"isolation_level": "REPEATABLE READ"})
    account = await session.get_one(Account, account_id)
    head = json.dumps(
        {
            "format": FORMAT,
            "version": FORMAT_VERSION,
            "vault_id": account.vault_id,
            "kdf": {
                "alg": "argon2id13",
                "ops": account.kdf_ops,
                "mem": account.kdf_mem,
                "salt": account.kdf_salt,
            },
            "wrap_pw": json.loads(account.wrap_pw),
        }
    )
    start, end = f'{head[:-1]}, "records": ['.encode(), b"]}"
    count, contents = (
        await session.execute(
            select(
                func.count(),
                func.coalesce(
                    func.sum(
                        func.octet_length(Record.id)
                        + func.octet_length(cast(Record.version, String))
                        + func.octet_length(Record.nonce)
                        + func.octet_length(Record.ct)
                    ),
                    0,
                ),
            ).where(Record.account_id == account_id, *_LIVE)
        )
    ).one()
    size = len(start) + len(end) + contents + count * _RECORD_FRAME + max(count - 1, 0)

    async def pieces() -> AsyncIterator[bytes]:
        yield start
        rows = await session.stream(
            select(Record.id, Record.version, Record.nonce, Record.ct)
            .where(Record.account_id == account_id, *_LIVE)
            .execution_options(yield_per=RECORDS_AT_ONCE)
        )
        separator = ""
        async for row in rows:
            yield (separator + _RECORD.format(*row)).encode()
            separator = ","
        yield end

    return VaultFile(size=size, revision=account.revision, wrap_hash=wrap_hash(account), pieces=pieces())


def _in_service(account: Account) -> bool:
    return account.disabled_at is None and account.erase_at is None and account.email_verified_at is not None


async def _current(session: AsyncSession, destination_id: str) -> tuple[BackupDestination, Account] | None:
    if not await is_on(session):
        return None
    row = (
        await session.execute(
            select(BackupDestination, Account)
            .join(Account, Account.id == BackupDestination.account_id)
            .where(BackupDestination.id == destination_id)
            .execution_options(populate_existing=True)
        )
    ).one_or_none()
    return (row[0], row[1]) if row is not None and _in_service(row[1]) else None


async def run_alerts(app: FastAPI) -> None:
    while True:
        try:
            await send_alerts(app.state.mailer)
        except Exception:  # noqa: BLE001
            logger.exception("The backup alerts stopped; they go on in %s seconds", ALERTS_EVERY_SECONDS)
        await asyncio.sleep(ALERTS_EVERY_SECONDS)


async def run() -> None:
    while True:
        worked = False
        try:
            worked = await take_turn()
        except Exception:  # noqa: BLE001
            logger.exception("The backups stopped; they go on in %s seconds", IDLE_SECONDS)
        if not worked:
            with suppress(TimeoutError):
                await asyncio.wait_for(changed.wait(), IDLE_SECONDS)
            changed.clear()


async def take_turn() -> bool:
    turn = await _next_turn()
    if turn is None:
        return False
    if turn.backs_up:
        await _back_up(turn.destination_id)
    await _clean(turn.destination_id)
    return True


@dataclass(frozen=True)
class Turn:
    destination_id: str
    backs_up: bool


async def _next_turn() -> Turn | None:
    now = clock.now()
    async with async_session() as session:
        on = await is_on(session)
        rows = await session.execute(
            select(BackupDestination, Account)
            .join(Account, Account.id == BackupDestination.account_id)
            .order_by(BackupDestination.attempted_at.asc().nulls_first(), BackupDestination.created_at)
        )
        counts = dict(
            (
                await session.execute(
                    select(BackupFile.destination_id, func.count()).group_by(BackupFile.destination_id)
                )
            ).all()
        )
        newest = await _newest_files(session)
        turn = None
        for destination, account in rows:
            served = on and _in_service(account)
            waits = served and _is_due(newest.get(destination.id), account, now)
            if not waits:
                destination.waiting_since = destination.failure_mailed_at = None
            elif destination.waiting_since is None:
                destination.waiting_since = now
            backs_up = waits and _may_try(destination.retry_at, now)
            has_surplus = counts.get(destination.id, 0) > destination.keep
            if not has_surplus:
                destination.cleaning_retry_at = None
            cleans = served and has_surplus and _may_try(destination.cleaning_retry_at, now)
            if turn is None and (backs_up or cleans):
                destination.attempted_at = now
                turn = Turn(destination.id, backs_up)
        await session.commit()
        return turn


def _may_try(retry_at: datetime | None, now: datetime) -> bool:
    return retry_at is None or retry_at <= now


async def _newest_files(session: AsyncSession) -> dict[str, BackupFile]:
    rows = await session.scalars(
        select(BackupFile)
        .distinct(BackupFile.destination_id)
        .order_by(BackupFile.destination_id, BackupFile.created_at.desc())
    )
    return {file.destination_id: file for file in rows}


def _is_due(newest: BackupFile | None, account: Account, now: datetime) -> bool:
    if newest is None:
        return True
    is_same = (newest.revision, newest.wrap_hash) == (account.revision, wrap_hash(account))
    return not is_same and now - newest.created_at >= BACKUP_EVERY


async def _back_up(destination_id: str) -> None:
    async with async_session() as session:
        current = await _current(session, destination_id)
        if current is None:
            return
        options, account_id = options_of(current[0]), current[1].id
    created_at = clock.now()
    name = file_name(created_at)
    try:
        async with async_session() as snapshot:
            file = await vault_file(snapshot, account_id)
            if not await _upload_while_wanted(destination_id, options, name, file):
                return
    except DestinationFailed as failure:
        await _note(destination_id, last_error=failure.code.value, retry_at=clock.now() + RETRY_AFTER)
        return
    except Exception:
        await _note(destination_id, last_error=ErrorCode.backup_failed.value, retry_at=clock.now() + RETRY_AFTER)
        raise
    async with async_session() as session:
        destination = await session.get(BackupDestination, destination_id, with_for_update=True)
        if destination is None:
            return
        session.add(
            BackupFile(
                id=accounts.new_id(),
                destination_id=destination_id,
                name=name,
                created_at=created_at,
                size=file.size,
                revision=file.revision,
                wrap_hash=file.wrap_hash,
            )
        )
        destination.last_error = None
        destination.retry_at = None
        destination.waiting_since = None
        destination.failure_mailed_at = None
        await session.commit()


async def _upload_while_wanted(destination_id: str, options: DestinationOptions, name: str, file: VaultFile) -> bool:
    upload = asyncio.create_task(destinations.upload(options, name, file.size, file.pieces, seconds=TRANSFER_SECONDS))
    uploaded = False
    try:
        while not (await asyncio.wait({upload}, timeout=RECHECK_SECONDS))[0]:
            async with async_session() as session:
                if await _current(session, destination_id) is None:
                    return False
        await upload
        uploaded = True
        return True
    finally:
        if not uploaded:
            upload.cancel()
            await asyncio.gather(upload, return_exceptions=True)
            with suppress(DestinationFailed):
                await destinations.delete(options, [name], seconds=LEFTOVER_SECONDS)


async def _clean(destination_id: str) -> None:
    async with async_session() as session:
        current = await _current(session, destination_id)
        if current is None or not _may_try(current[0].cleaning_retry_at, clock.now()):
            return
        options, is_clean = options_of(current[0]), False
        rows = await session.execute(
            select(BackupFile.name, BackupFile.size)
            .where(BackupFile.destination_id == destination_id)
            .order_by(BackupFile.created_at.desc())
        )
        sizes = {name: size for name, size in rows}
        if len(sizes) <= current[0].keep:
            return
    with suppress(DestinationFailed):
        is_clean = await _delete_surplus(destination_id, options, sizes)
    await _note(destination_id, cleaning_retry_at=None if is_clean else clock.now() + RETRY_AFTER)


async def _delete_surplus(destination_id: str, options: DestinationOptions, sizes: dict[str, int]) -> bool:
    there = await destinations.existing(options, sizes, seconds=CLEANING_SECONDS)
    async with async_session() as session:
        current = await _current(session, destination_id)
        if current is None:
            return True
        keep = current[0].keep
    surplus = [name for name in sizes if name in there][keep:]
    if surplus:
        await destinations.delete(options, surplus, seconds=CLEANING_SECONDS)
        there = await destinations.existing(options, sizes, seconds=CLEANING_SECONDS)
    gone = [name for name in sizes if name not in there]
    async with async_session() as session:
        await session.execute(
            delete_rows(BackupFile).where(BackupFile.destination_id == destination_id, BackupFile.name.in_(gone))
        )
        await session.commit()
    return len(there) <= keep


async def _note(destination_id: str, **values: object) -> None:
    async with async_session() as session:
        await session.execute(update(BackupDestination).where(BackupDestination.id == destination_id).values(**values))
        await session.commit()


async def send_alerts(mailer: Mailer) -> None:
    async with async_session() as session:
        waiting = list(
            await session.scalars(
                select(BackupDestination.id).where(
                    BackupDestination.waiting_since <= clock.now() - ALERT_AFTER,
                    BackupDestination.failure_mailed_at.is_(None),
                )
            )
        )
    for destination_id in waiting:
        await _alert(mailer, destination_id)


async def _alert(mailer: Mailer, destination_id: str) -> None:
    async with async_session() as session:
        current = await _current(session, destination_id)
        if current is None:
            return
        destination, account = current
        waiting_since = destination.waiting_since
        if waiting_since is None or waiting_since > clock.now() - ALERT_AFTER:
            return
        place = options_of(destination).place
        if not await notify(
            mailer, session, to=account.email, locale=account.locale, kind="backup_failing", place=place
        ):
            return
        await session.execute(
            update(BackupDestination)
            .where(BackupDestination.id == destination_id, BackupDestination.waiting_since == waiting_since)
            .values(failure_mailed_at=clock.now())
        )
        await session.commit()
