import asyncio
import json
import os
import secrets
import shutil
import uuid
from datetime import timedelta

import pytest
from sqlalchemy import select, update

from app import backups, clock, destinations
from app.db import async_session
from app.main import app
from app.models import Account, AuditEntry, BackupDestination, BackupFile
from app.protocol import ErrorCode
from app.routers.backup import Download
from tests.backup_servers import free_port, host_key, serving
from tests.test_accounts import Keys, b64, bearer, mail, register, verify  # noqa: F401
from tests.test_sync import clean, live, push, tombstone  # noqa: F401
from tests.test_totp import turn_on

KINDS = ("s3", "sftp", "sftp-key", "ftp", "webdav")
DESTINATIONS = "/api/backup/destinations"


@pytest.fixture
async def owner(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    token = await register(client, keys)
    await verify(client, mail, keys)
    keys.auth = bearer(token)
    return keys


@pytest.fixture
async def files(tmp_path):
    async with serving("webdav", tmp_path) as served:
        yield served


@pytest.fixture
def later(monkeypatch):
    moved = timedelta()
    real = clock.now

    def move(**by):
        nonlocal moved
        moved += timedelta(**by)

    monkeypatch.setattr(clock, "now", lambda: real() + moved)
    return move


def trusting(monkeypatch, tmp_path):
    own = destinations._own_environment
    monkeypatch.setattr(
        destinations, "_own_environment", lambda: own() | {"SSL_CERT_FILE": str(tmp_path / "server.crt")}
    )


async def add(client, owner, options, keep=30, **proof):
    body = {"auth_key": owner.auth_key, "options": options, "keep": keep, **proof}
    return await client.post(DESTINATIONS, json=body, headers=owner.auth)


async def added(client, owner, options, keep=30) -> str:
    res = await add(client, owner, options, keep)
    assert res.status_code == 201, res.text
    return res.json()["id"]


async def shown(client, owner) -> dict:
    [destination] = (await client.get(DESTINATIONS, headers=owner.auth)).json()["destinations"]
    return destination


async def listed(client, owner, destination_id) -> list[dict]:
    res = await client.get(f"{DESTINATIONS}/{destination_id}/files", headers=owner.auth)
    assert res.status_code == 200, res.text
    return res.json()


async def new_record(client, owner) -> dict:
    record = live(str(uuid.uuid4()), 1)
    await push(client, owner.auth, record)
    return record


@pytest.mark.parametrize("kind", KINDS)
async def test_a_vault_goes_to_the_destination_and_comes_back(client, mail, owner, tmp_path, kind):  # noqa: F811
    async with serving(kind, tmp_path) as served:
        kept, removed = await new_record(client, owner), await new_record(client, owner)
        await push(client, owner.auth, tombstone(removed["id"], 2))
        destination_id = await added(client, owner, served.options)
        assert await backups.take_turn()
        assert not await backups.take_turn()

        [file] = await listed(client, owner, destination_id)
        res = await client.get(f"{DESTINATIONS}/{destination_id}/files/{file['id']}", headers=owner.auth)
        assert res.status_code == 200, res.text
        [name] = served.names()
        assert next(served.files.rglob(name)).read_bytes() == res.content
        assert len(res.content) == file["size"] == int(res.headers["content-length"])
        assert json.loads(res.content) == {
            "format": "tildeck-backup",
            "version": 1,
            "vault_id": owner.vault_id,
            "kdf": owner.kdf,
            "wrap_pw": owner.wrap_pw,
            "records": [{key: kept[key] for key in ("id", "version", "nonce", "ct")}],
        }
        view = await shown(client, owner)
        assert (view["error"], view["cleaning_failed"], view["backed_up_at"]) == (None, False, file["created_at"])
        secret_values = {"password", "private_key", "passphrase", "secret_access_key"} & served.options.keys()
        assert secret_values and not any(served.options[key] in json.dumps(view) for key in secret_values)

        options = destinations.DestinationOptions(**served.options)
        for size, there in ((file["size"], {name}), (file["size"] + 1, set())):
            assert await destinations.existing(options, {name: size, "other.json": 1}, seconds=20) == there
        await destinations.delete(options, [name], seconds=20)
        assert served.names() == []


@pytest.mark.parametrize("count", [0, 1, 45])
async def test_the_size_is_known_before_the_upload(client, owner, count):
    if count:
        await push(client, owner.auth, *[live(str(uuid.uuid4()), 1) for _ in range(count)])
    async with async_session() as session:
        account_id = await session.scalar(select(Account.id))
    async with async_session() as session:
        file = await backups.vault_file(session, account_id)
        content = b"".join([piece async for piece in file.pieces])
    assert len(content) == file.size and len(json.loads(content)["records"]) == count


async def test_a_change_during_the_upload_waits_for_the_next_backup(client, owner, files, later, monkeypatch):
    first = await new_record(client, owner)
    destination_id = await added(client, owner, files.options)
    upload = destinations.upload

    async def changed_meanwhile(*args, **kwargs):
        await new_record(client, owner)
        await upload(*args, **kwargs)

    monkeypatch.setattr(destinations, "upload", changed_meanwhile)
    await backups.take_turn()
    [file] = await listed(client, owner, destination_id)
    content = (await client.get(f"{DESTINATIONS}/{destination_id}/files/{file['id']}", headers=owner.auth)).json()
    assert [record["id"] for record in content["records"]] == [first["id"]]
    monkeypatch.setattr(destinations, "upload", upload)
    later(hours=25)
    assert await backups.take_turn()


async def test_a_backup_is_made_at_most_once_a_day_and_only_after_a_change(client, owner, files, later):
    destination_id = await added(client, owner, files.options)
    assert await backups.take_turn()
    later(hours=25)
    assert not await backups.take_turn()
    await new_record(client, owner)
    assert await backups.take_turn()
    await new_record(client, owner)
    later(hours=23)
    assert not await backups.take_turn()
    later(hours=2)
    assert await backups.take_turn()

    async with async_session() as session:
        await session.execute(update(Account).values(wrap_pw=json.dumps({"nonce": b64(24), "ct": b64(48)})))
        await session.commit()
    later(hours=25)
    assert await backups.take_turn()
    assert len(await listed(client, owner, destination_id)) == 4


async def backed_up(client, owner, later, times):
    for _ in range(times):
        await new_record(client, owner)
        later(hours=25)
        assert await backups.take_turn()


async def test_only_the_oldest_backups_of_the_server_are_deleted(client, owner, files, later):
    destination_id = await added(client, owner, files.options, keep=2)
    foreign = files.files / "deep/backups/tildeck-20200101T000000Z-mine.json"
    foreign.write_text("mine")
    await backed_up(client, owner, later, 2)
    oldest, newest = (await listed(client, owner, destination_id))[::-1]
    await backed_up(client, owner, later, 1)
    left = [file["id"] for file in await listed(client, owner, destination_id)]
    assert len(left) == 2 and oldest["id"] not in left and newest["id"] in left
    assert len(files.names()) == 3 and foreign.exists()


@pytest.mark.parametrize("lose", [lambda file: file.unlink(), lambda file: os.truncate(file, 10)])
async def test_the_last_whole_backup_is_never_deleted(client, owner, files, later, lose):
    destination_id = await added(client, owner, files.options)
    await backed_up(client, owner, later, 1)
    [oldest] = files.names()
    await backed_up(client, owner, later, 1)
    [newest] = set(files.names()) - {oldest}
    lose(files.files / "deep/backups" / newest)
    res = await client.patch(f"{DESTINATIONS}/{destination_id}", json={"keep": 1}, headers=owner.auth)
    assert res.status_code == 204
    assert await backups.take_turn()
    assert oldest in files.names()
    assert len(await listed(client, owner, destination_id)) == 1


async def keeps_ten(client, owner, destination_id, monkeypatch):
    res = await client.patch(f"{DESTINATIONS}/{destination_id}", json={"keep": 10}, headers=owner.auth)
    assert res.status_code == 204


@pytest.mark.parametrize("change", [keeps_ten, lambda *given: switched_off(*given), lambda *given: removed(*given)])
async def test_what_changes_while_the_files_are_listed_is_followed(client, owner, files, later, monkeypatch, change):
    destination_id = await added(client, owner, files.options)
    await backed_up(client, owner, later, 3)
    await client.patch(f"{DESTINATIONS}/{destination_id}", json={"keep": 1}, headers=owner.auth)
    existing = destinations.existing

    async def changed_meanwhile(*args, **kwargs):
        there = await existing(*args, **kwargs)
        await change(client, owner, destination_id, monkeypatch)
        return there

    monkeypatch.setattr(destinations, "existing", changed_meanwhile)
    assert await backups.take_turn()
    assert len(files.names()) == 3


async def test_old_backups_that_stay_are_reported_and_tried_again(client, owner, files, later, monkeypatch):
    await added(client, owner, files.options, keep=1)
    await backed_up(client, owner, later, 1)
    delete = destinations.delete

    async def falsely_succeeds(*args, **kwargs):
        pass

    monkeypatch.setattr(destinations, "delete", falsely_succeeds)
    await backed_up(client, owner, later, 1)
    view = await shown(client, owner)
    assert (view["cleaning_failed"], view["error"]) == (True, None)
    assert not await backups.take_turn()
    monkeypatch.setattr(destinations, "delete", delete)
    later(hours=1)
    assert await backups.take_turn()
    assert (await shown(client, owner))["cleaning_failed"] is False
    assert len(files.names()) == 1


async def test_a_failed_deletion_is_forgotten_when_nothing_is_left_to_delete(client, owner, files, later, monkeypatch):
    destination_id = await added(client, owner, files.options, keep=1)
    await backed_up(client, owner, later, 1)

    async def fails(*args, **kwargs):
        raise destinations.DestinationFailed(ErrorCode.backup_failed)

    monkeypatch.setattr(destinations, "delete", fails)
    await backed_up(client, owner, later, 1)
    assert (await shown(client, owner))["cleaning_failed"] is True
    await keeps_ten(client, owner, destination_id, monkeypatch)
    assert not await backups.take_turn()
    assert (await shown(client, owner))["cleaning_failed"] is False


async def test_a_download_that_nobody_reads_ends(monkeypatch):
    monkeypatch.setattr(backups, "TRANSFER_SECONDS", 0.2)
    ended = asyncio.Event()

    async def rest():
        try:
            while True:
                yield b"more"
        finally:
            ended.set()

    async def never(*message):
        await asyncio.Event().wait()

    pieces = rest()
    await anext(pieces)
    await asyncio.wait_for(Download(b"first", pieces)({"type": "http", "asgi": {}}, never, never), 5)
    assert ended.is_set()


async def test_a_failing_destination_is_retried_and_reported_by_email_once(client, mail, owner, files, later):  # noqa: F811
    await added(client, owner, files.options)
    await new_record(client, owner)
    files.stop()
    assert await backups.take_turn()
    assert (await shown(client, owner))["error"] == "backup_unreachable"
    assert not await backups.take_turn()
    later(hours=1)
    assert await backups.take_turn()
    sent = len(mail.sent)
    await backups.send_alerts(app.state.mailer)
    assert len(mail.sent) == sent
    later(hours=48)
    await backups.send_alerts(app.state.mailer)
    await backups.send_alerts(app.state.mailer)
    [message] = mail.sent[sent:]
    assert message.subject == "Your Tildeck vault has not been backed up for two days"
    assert files.options["url"] in message.body and files.options["password"] not in message.body


async def test_a_good_backup_ends_the_failure(client, owner, files, later, monkeypatch):
    await added(client, owner, files.options)
    upload = destinations.upload

    async def fails(*args, **kwargs):
        raise destinations.DestinationFailed(ErrorCode.backup_failed)

    monkeypatch.setattr(destinations, "upload", fails)
    await backups.take_turn()
    assert (await shown(client, owner))["error"] == "backup_failed"
    monkeypatch.setattr(destinations, "upload", upload)
    later(hours=1)
    assert await backups.take_turn()
    assert (await shown(client, owner))["error"] is None
    async with async_session() as session:
        destination = await session.scalar(select(BackupDestination))
        assert (destination.waiting_since, destination.retry_at) == (None, None)


async def switched_off(client, owner, destination_id, monkeypatch):
    monkeypatch.setenv("BACKUPS", "off")


async def removed(client, owner, destination_id, monkeypatch):
    res = await client.delete(f"{DESTINATIONS}/{destination_id}", headers=owner.auth)
    assert res.status_code == 204


async def disabled(client, owner, destination_id, monkeypatch):
    async with async_session() as session:
        await session.execute(update(Account).values(disabled_at=clock.now()))
        await session.commit()


@pytest.mark.parametrize("end", [switched_off, removed, disabled])
async def test_an_upload_stops_when_it_is_no_longer_wanted(client, owner, files, monkeypatch, end):
    monkeypatch.setattr(backups, "RECHECK_SECONDS", 0.2)
    destination_id = await added(client, owner, files.options)
    vault_file = backups.vault_file

    async def endless(session, account_id):
        file = await vault_file(session, account_id)

        async def pieces():
            yield secrets.token_bytes(1024 * 1024)
            await asyncio.sleep(60)

        return backups.VaultFile(10 * 1024 * 1024, file.revision, file.wrap_hash, pieces())

    monkeypatch.setattr(backups, "vault_file", endless)
    turn = asyncio.create_task(backups.take_turn())
    await asyncio.sleep(1)
    assert not turn.done()
    await end(client, owner, destination_id, monkeypatch)
    await asyncio.wait_for(turn, 20)
    assert files.names() == []
    async with async_session() as session:
        assert (await session.scalars(select(BackupFile))).all() == []
    assert not await backups.take_turn()


@pytest.mark.parametrize("kind", [*KINDS, "ftps"])
async def test_wrong_access_details_are_told_apart(client, owner, tmp_path, monkeypatch, kind):
    async with serving(kind, tmp_path) as served:
        trusting(monkeypatch, tmp_path)
        secret = "secret_access_key" if kind == "s3" else "passphrase" if kind == "sftp-key" else "password"
        res = await add(client, owner, served.options | {secret: secrets.token_urlsafe(24)})
        assert (res.status_code, res.json()) == (502, {"error": "backup_sign_in_refused"})
        served.stop()
        res = await add(client, owner, served.options)
        assert (res.status_code, res.json()) == (502, {"error": "backup_unreachable"})
    assert (await client.get(DESTINATIONS, headers=owner.auth)).json() == {"enabled": True, "destinations": []}


async def test_a_server_with_another_identity_is_refused(client, owner, tmp_path):
    async with serving("sftp", tmp_path) as served:
        res = await client.post(
            "/api/backup/host-key",
            json={"host": "127.0.0.1", "port": served.options["port"]},
            headers=owner.auth,
        )
        assert res.status_code == 200 and res.json()["host_key"] == served.options["host_key"]
        assert res.json()["fingerprint"].startswith("SHA256:")
        res = await add(client, owner, served.options | {"host_key": host_key(tmp_path)[1]})
        assert (res.status_code, res.json()) == (502, {"error": "backup_host_key_changed"})
    async with serving("ftps", tmp_path) as served:
        res = await add(client, owner, served.options)
        assert (res.status_code, res.json()) == (502, {"error": "backup_certificate_refused"})
    res = await client.post("/api/backup/host-key", json={"host": "127.0.0.1", "port": free_port()}, headers=owner.auth)
    assert (res.status_code, res.json()) == (502, {"error": "backup_unreachable"})


@pytest.mark.parametrize(
    "options",
    [
        {"kind": "s3", "bucket": "vault"},
        {"kind": "sftp", "host": "-oProxyCommand=id", "port": 22},
        {"kind": "webdav", "url": "file:///etc"},
        {"kind": "webdav", "url": "https://user:word@dav.example.test/files"},
        {"kind": "webdav", "url": "https://dav.example.test/files?token=word"},
        {"kind": "webdav", "url": "https://dav.example.test", "folder": "a\nb"},
    ],
)
async def test_incomplete_or_malformed_details_are_refused(client, owner, options):
    res = await add(client, owner, options)
    assert (res.status_code, res.json()) == (422, {"error": "invalid_request"})


@pytest.mark.parametrize(
    "lose",
    [
        lambda file: file.unlink(),
        lambda file: os.truncate(file, 0),
        lambda file: os.truncate(file, 10),
        lambda file: shutil.rmtree(file.parent),
    ],
)
async def test_a_file_that_is_gone_is_told_and_forgotten(client, owner, files, lose):
    destination_id = await added(client, owner, files.options)
    await backups.take_turn()
    [file] = await listed(client, owner, destination_id)
    [lost] = files.names()
    lose(files.files / "deep/backups" / lost)
    res = await client.get(f"{DESTINATIONS}/{destination_id}/files/{file['id']}", headers=owner.auth)
    assert (res.status_code, res.json()) == (404, {"error": "backup_file_missing"})
    assert await listed(client, owner, destination_id) == []
    assert await backups.take_turn()
    assert len(set(files.names()) - {lost}) == 1


async def test_adding_and_removing_is_logged_and_mailed(client, mail, owner, files):  # noqa: F811
    destination_id = await added(client, owner, files.options)
    message = mail.sent[-1]
    assert message.subject == "A backup destination was added to your Tildeck account"
    assert files.options["url"] in message.body and files.options["password"] not in message.body
    await backups.take_turn()
    await removed(client, owner, destination_id, None)
    assert len(files.names()) == 1, "the backups stay at the destination"
    async with async_session() as session:
        entries = (
            await session.scalars(
                select(AuditEntry).where(AuditEntry.entity_id == destination_id).order_by(AuditEntry.id)
            )
        ).all()
        assert [entry.action for entry in entries] == ["backup_destination_added", "backup_destination_removed"]
        assert all(files.options["password"] not in str(vars(entry)) for entry in entries)
        assert files.options["password"] not in str((await session.scalars(select(BackupDestination))).all())


async def test_adding_needs_the_password_the_code_and_room(client, owner, files, monkeypatch):
    res = await add(client, owner, files.options, auth_key=b64(32))
    assert (res.status_code, res.json()) == (401, {"error": "invalid_credentials"})
    for _ in range(5):
        await added(client, owner, files.options)
    res = await add(client, owner, files.options)
    assert (res.status_code, res.json()) == (409, {"error": "backup_too_many_destinations"})
    [first, *_] = (await client.get(DESTINATIONS, headers=owner.auth)).json()["destinations"]
    await removed(client, owner, first["id"], None)
    token = owner.auth["Authorization"].removeprefix("Bearer ")
    await turn_on(client, token, monkeypatch)
    res = await add(client, owner, files.options)
    assert (res.status_code, res.json()["error"]) == (401, "totp_required")


async def test_who_may_not_sync_or_is_someone_else_reaches_nothing(client, mail, owner, files, monkeypatch):  # noqa: F811
    destination_id = await added(client, owner, files.options)
    await backups.take_turn()
    [file] = await listed(client, owner, destination_id)
    other = Keys("other@example.test")
    other.auth = bearer(await register(client, other))
    assert (await add(client, other, files.options)).json() == {"error": "email_not_verified"}
    await verify(client, mail, other)
    path = f"{DESTINATIONS}/{destination_id}"
    for answer in (
        await client.get(f"{path}/files", headers=other.auth),
        await client.get(f"{path}/files/{file['id']}", headers=other.auth),
        await client.patch(path, json={"keep": 1}, headers=other.auth),
        await client.delete(path, headers=other.auth),
    ):
        assert (answer.status_code, answer.json()) == (404, {"error": "backup_destination_not_found"})

    monkeypatch.setenv("BACKUPS", "off")
    assert (await client.get(DESTINATIONS, headers=owner.auth)).json()["enabled"] is False
    for answer in (
        await add(client, owner, files.options),
        await client.get(f"{path}/files", headers=owner.auth),
        await client.patch(path, json={"keep": 1}, headers=owner.auth),
    ):
        assert (answer.status_code, answer.json()) == (403, {"error": "backups_disabled"})
    assert (await client.delete(path, headers=owner.auth)).status_code == 204


async def test_a_right_that_ends_during_the_check_adds_nothing(client, owner, files, monkeypatch):
    check = destinations.check

    async def signed_out_meanwhile(*args, **kwargs):
        await check(*args, **kwargs)
        await disabled(client, owner, None, None)

    monkeypatch.setattr(destinations, "check", signed_out_meanwhile)
    res = await add(client, owner, files.options)
    assert (res.status_code, res.json()) == (403, {"error": "account_disabled"})
    async with async_session() as session:
        assert (await session.scalars(select(BackupDestination))).all() == []
