import asyncio

import pytest

from app import team_log, teams
from app.team_log import EventRefused
from tests.team_log_examples import (
    DANA,
    FILE,
    NOAM,
    Log,
    accepted,
    add,
    b64,
    create,
    examples,
    needs_update,
    refused,
    replay,
    shared_records,
)
from tests.test_accounts import b64 as random_text
from tests.test_accounts import mail  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_sync import signed_up


def test_the_examples_that_the_app_reads_are_up_to_date():
    assert FILE.read_text("utf-8") == examples(), "write them again: python -m tests.team_log_examples > the file"


@pytest.mark.parametrize("name", accepted())
def test_a_list_that_follows_the_rules_is_accepted(name):
    log = accepted()[name]
    assert replay(log).number == len(log.events)


@pytest.mark.parametrize("name", refused())
def test_an_event_that_breaks_a_rule_is_refused_and_the_ones_before_it_are_not(name):
    log = refused()[name]
    if len(log.events) > 1:
        replay(Log(log.events[:-1]))
    with pytest.raises(EventRefused):
        replay(log)


@pytest.mark.parametrize("name", needs_update())
def test_the_server_refuses_what_a_newer_app_writes(name):
    with pytest.raises(EventRefused):
        replay(needs_update()[name])


@pytest.mark.parametrize("record", shared_records(), ids=lambda record: record["name"])
def test_a_shared_record_is_held_by_the_signature_of_its_author(record):
    signed = {
        name: value
        for name, value in record.items()
        if name not in ("name", "key_label", "check", "sealed_to_noam", "text")
    }
    keys = {person.account: team_log.PublicKeys(person.signing_key, person.receiving_key) for person in (DANA, NOAM)}
    author = keys.pop(record["author"])
    [other] = keys.values()
    assert teams.record_signature_holds(author, **signed)
    assert not teams.record_signature_holds(other, **signed)
    for name, value in signed.items():
        changed = not value if name == "deleted" else value + 1 if isinstance(value, int) else DANA.keys["signing_key"]
        assert not teams.record_signature_holds(author, **signed | {name: changed}), name


def test_a_team_has_at_most_100_members_and_50_vaults():
    log = Log.created()
    team = replay(log)

    def then(change):
        nonlocal log, team
        log = log.then(DANA, change)
        team = team_log.follow(team, *log.events[-1])

    def member(number):
        return add(NOAM, account=f"00000000-0000-4000-8000-{number:012}")

    def vault(number):
        return create({DANA: "manager"}, id=f"00000000-0000-4000-9000-{number:012}")

    for number in range(99):
        then(member(number))
    for number in range(50):
        then(vault(number))
    assert (len(team.members), len(team.vaults)) == (100, 50)
    for one_more in (member(99), vault(50)):
        with pytest.raises(EventRefused):
            team_log.follow(team, *log.then(DANA, one_more).events[-1])


def test_a_document_that_is_nested_too_deep_is_refused():
    with pytest.raises(EventRefused):
        team_log.decode(b"[" * 500_000)


def new_keys() -> dict:
    return {"signing_key": random_text(32), "receiving_key": random_text(32)}


async def publish(client, auth, keys):
    return await client.put("/api/teams/keys", json=keys, headers=auth)


async def test_the_first_published_keys_stay(client, mail):  # noqa: F811
    auth = await signed_up(client, mail)
    first, other = new_keys(), new_keys()
    answer = await publish(client, auth, first)
    assert answer.status_code == 200
    account_id = answer.json()["account_id"]
    for keys in (first, other):
        assert (await publish(client, auth, keys)).json() == {"account_id": account_id, **first}


async def test_two_devices_that_publish_at_once_get_the_same_keys(client, mail):  # noqa: F811
    auth = await signed_up(client, mail)
    answers = await asyncio.gather(*(publish(client, auth, new_keys()) for _ in range(5)))
    assert [answer.status_code for answer in answers] == [200] * 5
    assert len({answer.json()["signing_key"] for answer in answers}) == 1


async def test_every_account_has_its_own_keys(client, mail):  # noqa: F811
    one, two = [await signed_up(client, mail, f"{name}@example.test") for name in ("one", "two")]
    keys = new_keys()
    first = (await publish(client, one, keys)).json()
    second = (await publish(client, two, new_keys())).json()
    assert first["account_id"] != second["account_id"] and first["signing_key"] != second["signing_key"]


async def test_keys_have_to_be_32_bytes_in_the_one_form(client, mail):  # noqa: F811
    auth = await signed_up(client, mail)
    good = new_keys()
    for bad in (b64(bytes(31)), b64(bytes(33)), "", "?" * 44, b64(bytes(32))[:-2] + "B="):
        assert (await publish(client, auth, good | {"signing_key": bad})).status_code == 422
        assert (await publish(client, auth, good | {"receiving_key": bad})).status_code == 422
    assert (await publish(client, {"Tildeck-Protocol": "1"}, good)).status_code == 401


async def test_the_operator_turns_teams_off_and_the_keys_stay(client, mail, panel, monkeypatch):  # noqa: F811
    auth = await signed_up(client, mail)
    csrf, _ = await set_up(panel, monkeypatch)

    async def switch(value):
        answer = await panel.put("/api/admin/settings", json={"values": {"teams": value}}, headers=csrf)
        assert answer.status_code == 204

    async def available():
        return (await client.get("/api/account", headers=auth)).json()["teams_available"]

    keys = new_keys()
    assert await available()
    published = (await publish(client, auth, keys)).json()
    await switch("off")
    assert not await available()
    refused_now = await publish(client, auth, keys)
    assert (refused_now.status_code, refused_now.json()) == (403, {"error": "teams_disabled"})
    await switch("on")
    assert (await publish(client, auth, new_keys())).json() == published
