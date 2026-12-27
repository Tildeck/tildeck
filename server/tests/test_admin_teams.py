# ruff: noqa: F811
import asyncio
import json
from datetime import datetime, timedelta

import pytest
from alembic import command
from fastapi.routing import APIRoute
from sqlalchemy import delete, select, text
from sqlalchemy.ext.asyncio import create_async_engine
from sqlalchemy.pool import NullPool

from app import clock, housekeeping
from app.db import async_session, engine
from app.migrations_runner import make_config, upgrade_to_head
from app.models import Account, AuditEntry, TeamInvitation, TeamMember
from app.routers import admin as admin_routes
from app.routers import shared_vaults, teams
from tests.team_log_examples import about, set_vault
from tests.test_account_races import in_order
from tests.test_accounts import mail  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_operations import spare_database  # noqa: F401
from tests.test_team_routes import (  # noqa: F401
    OnServer,
    dana,
    member,
    no_teams_left,
    noam,
    refusal,
    ruth,
    shared,
)

LOCK_TEAM = "SELECT id FROM teams WHERE id = :t FOR UPDATE"
LOCK_INVITATION = "SELECT id FROM team_invitations WHERE id = :i FOR UPDATE"
NO_TEAM, NO_VAULT, GONE = (404, "team_not_found"), (404, "shared_vault_not_found"), (404, "not_found")


class Administrator:
    def __init__(self, client, csrf):
        self.client, self.csrf = client, csrf

    async def get(self, path):
        answer = await self.client.get(f"/api/admin{path}")
        assert answer.status_code == 200, answer.json()
        return answer.json()

    async def post(self, path):
        return await self.client.post(f"/api/admin{path}", headers=self.csrf)

    async def cut_off(self, team, person):
        return await self.post(f"/teams{team.path}/members/{person.account}/cut-off")

    async def take_back(self, team, person):
        return await self.post(f"/teams{team.path}/members/{person.account}/take-back")

    async def team(self, team):
        return await self.get(f"/teams{team.path}")

    async def member(self, team, person):
        return next(m for m in (await self.team(team))["member_list"] if m["account_id"] == person.account)


@pytest.fixture
async def administrator(panel, monkeypatch):
    csrf, _ = await set_up(panel, monkeypatch)
    return Administrator(panel, csrf)


async def stored(team, person) -> TeamMember:
    async with async_session() as session:
        return await session.get(TeamMember, (team.id, person.account))


async def log_of(team, *actions) -> list[tuple]:
    async with async_session() as session:
        rows = await session.scalars(
            select(AuditEntry)
            .where(AuditEntry.entity_id == team.id, AuditEntry.action.in_(actions))
            .order_by(AuditEntry.id)
        )
        return [(row.source, row.actor, row.action, row.new_value) for row in rows]


async def take_off(shared, by, person, access):
    assert (await shared.replace_key(by, access, [], revision=0)).status_code == 204
    await shared.team.change(by, about("remove_member", person))


async def test_an_administrator_sees_teams_as_metadata(shared, administrator, dana, noam, ruth):
    await shared.push(ruth, shared.record(ruth), shared.record(ruth))
    record = shared.record(ruth)
    await shared.push(ruth, record)
    await shared.push(ruth, shared.record(ruth, record["id"], version=2, deleted=True))
    other = await OnServer.created(noam, "Later")
    listed = await administrator.get("/teams")
    assert listed["teams_on"] is True
    assert [(t["name"], t["members"], t["vaults"], t["managed"]) for t in listed["teams"]] == [
        ("Later", 1, 0, True),
        ("Operations", 3, 1, True),
    ]
    assert [f"/{t['id']}" for t in listed["teams"]] == [other.path, shared.team.path]

    team = await administrator.team(shared.team)
    assert {k: team[k] for k in listed["teams"][1]} == listed["teams"][1]
    assert [(m["account_id"], m["email"], m["owner"], m["roles"]) for m in team["member_list"]] == [
        (dana.account, dana.email, True, [{"vault_id": shared.id, "role": "manager"}]),
        (noam.account, noam.email, False, [{"vault_id": shared.id, "role": "manager"}]),
        (ruth.account, ruth.email, False, [{"vault_id": shared.id, "role": "editor"}]),
    ]
    for one in team["member_list"]:
        joined = datetime.fromisoformat(one["joined_at"])
        assert abs(clock.now() - joined) < timedelta(minutes=5)
        assert (one["left_at"], one["cut_off_at"]) == (None, None)
    assert team["vault_list"] == [{"id": shared.id, "records": 2, "storage_bytes": 3 * 64}]

    [of_ruth] = (await administrator.get(f"/users/{ruth.account}"))["teams"]
    assert (f"/{of_ruth['id']}", of_ruth["name"], of_ruth["owner"]) == (shared.team.path, "Operations", False)
    assert [t["name"] for t in (await administrator.get(f"/users/{noam.account}"))["teams"]] == ["Operations", "Later"]


async def test_no_answer_to_the_panel_holds_a_key_a_signature_or_a_ciphertext(shared, administrator, dana):
    record = shared.record(dana)
    await shared.push(dana, record)
    seen = json.dumps(
        [
            await administrator.get("/teams"),
            await administrator.team(shared.team),
            await administrator.get(f"/users/{dana.account}"),
        ]
    )
    events = [value for event in shared.team.log.example() for value in event.values()]
    secret = [*dana.keys.values(), *shared.keys_sent, *events, record["ct"], record["nonce"], record["signature"]]
    assert not [value for value in secret if value in seen]


async def test_a_team_without_an_owner_who_is_served_has_nobody_to_manage_it(administrator, dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)

    async def managed():
        [row] = (await administrator.get("/teams"))["teams"]
        assert (await administrator.team(team))["managed"] == row["managed"]
        return row["managed"]

    await administrator.post(f"/users/{dana.account}/disable")
    assert not await managed()
    await administrator.post(f"/users/{dana.account}/enable")
    assert await managed()
    await administrator.cut_off(team, dana)
    assert not await managed()
    await administrator.take_back(team, dana)
    assert await managed()
    await administrator.client.delete(f"/api/admin/users/{dana.account}", headers=administrator.csrf)
    assert not await managed()
    gone = await administrator.member(team, dana)
    assert (gone["email"], gone["owner"]) == (None, True)
    assert refusal(await administrator.cut_off(team, dana)) == GONE


async def erase(administrator, *people):
    answers = await asyncio.gather(
        *(administrator.client.delete(f"/api/admin/users/{p.account}", headers=administrator.csrf) for p in people)
    )
    assert {answer.status_code for answer in answers} == {204}


async def left_of(shared) -> list[int]:
    async with async_session() as session:
        return [
            (await session.execute(text(count), {"t": shared.team.id, "v": shared.id})).scalar_one()
            for count in (
                "SELECT count(*) FROM teams WHERE id = :t",
                "SELECT count(*) FROM team_events WHERE team_id = :t",
                "SELECT count(*) FROM shared_records WHERE vault_id = :v",
            )
        ]


async def test_a_team_is_erased_with_the_last_account_in_it(shared, administrator, dana, noam, ruth):
    other = await OnServer.created(ruth, "Other")
    await shared.push(dana, shared.record(dana))
    await erase(administrator, dana, noam)
    assert (await left_of(shared))[0] == 1
    assert (await ruth.post(f"{shared.team.path}/leave")).status_code == 204
    assert await left_of(shared) == [0, 0, 0]
    assert [t["name"] for t in (await administrator.get("/teams"))["teams"]] == ["Other"]
    await erase(administrator, ruth)
    assert (await administrator.get("/teams"))["teams"] == []
    assert refusal(await administrator.client.get(f"/api/admin/teams{other.path}")) == GONE


async def test_a_team_is_erased_when_its_last_accounts_go_at_the_same_time(shared, administrator, dana, noam, ruth):
    await erase(administrator, dana, noam, ruth)
    assert await left_of(shared) == [0, 0, 0]


async def test_a_team_whose_erasure_was_interrupted_is_erased_later(shared, dana, noam, ruth, mail):
    async with async_session() as session:
        await session.execute(delete(Account).where(Account.id.in_([p.account for p in (dana, noam, ruth)])))
        await session.commit()
    assert (await left_of(shared))[0] == 1
    await housekeeping.tidy(mail)
    assert await left_of(shared) == [0, 0, 0]


async def test_an_erased_team_that_is_created_again_starts_from_its_first_event(administrator, dana, noam):
    team = await OnServer.created(dana)
    [first] = team.log.example()
    await team.join(dana, noam)
    await team.change(dana, about("add_owner", noam))
    await team.change(noam, about("remove_owner", dana))
    assert (await dana.post(f"{team.path}/leave")).status_code == 204
    await erase(administrator, noam)
    assert (await dana.post("", **first)).status_code == 204
    page = (await dana.get(team.path)).json()
    assert (page["number"], page["events"]) == (1, [first])


async def test_a_team_stays_for_an_account_that_is_cut_off(shared, administrator, dana, noam, ruth):
    await administrator.cut_off(shared.team, noam)
    await erase(administrator, dana, ruth)
    assert (await left_of(shared))[0] == 1


async def test_a_deleted_team_is_not_shown_and_not_changed(shared, administrator, dana, ruth):
    await shared.team.change(dana, {"type": "delete_team"})
    assert (await administrator.get("/teams"))["teams"] == []
    assert (await administrator.get(f"/users/{ruth.account}"))["teams"] == []
    assert refusal(await administrator.client.get(f"/api/admin/teams{shared.team.path}")) == GONE
    assert refusal(await administrator.cut_off(shared.team, ruth)) == GONE


async def test_someone_cut_off_is_not_served_a_team_that_is_deleted_later(shared, administrator, dana, noam, ruth):
    await administrator.cut_off(shared.team, noam)
    await shared.team.change(dana, {"type": "delete_team"})
    assert (await noam.overview())["teams"] == []
    assert refusal(await noam.get(shared.team.path)) == NO_TEAM
    assert (await ruth.get(shared.team.path)).json()["events"] == shared.team.log.example()


async def test_only_a_signed_in_administrator_sees_and_changes_teams(shared, administrator, dana, ruth):
    team = f"/api/admin/teams{shared.team.path}"
    member_path = f"{team}/members/{ruth.account}"
    changes = [f"{member_path}/cut-off", f"{member_path}/take-back"]
    for change in changes:
        for headers in ({}, {"X-CSRF-Token": "x" * 43}):
            refused = await administrator.client.post(change, headers=headers)
            assert refusal(refused) == (403, "csrf_failed")
    for headers in ({}, administrator.csrf, dana.auth):
        for path in ("/api/admin/teams", team):
            assert refusal(await dana.client.get(path, headers=headers)) == (401, "unauthorized")
        for change in changes:
            assert refusal(await dana.client.post(change, headers=headers)) == (401, "unauthorized")
    assert (await stored(shared.team, ruth)).cut_off_at is None


def test_an_administrator_can_only_look_cut_off_and_take_back():
    offered = {
        (method, route.path.removeprefix("/api/admin/teams"))
        for route in admin_routes.router.routes
        if isinstance(route, APIRoute) and "/teams" in route.path
        for method in route.methods
    }
    assert offered == {
        ("GET", ""),
        ("GET", "/{team_id}"),
        ("POST", "/{team_id}/members/{account_id}/cut-off"),
        ("POST", "/{team_id}/members/{account_id}/take-back"),
    }


async def test_every_route_of_a_team_ends_for_someone_cut_off(shared, administrator, dana, noam, ruth):
    team = shared.team
    known = shared.record(noam)
    await shared.push(noam, known)
    everyone = {dana: "manager", noam: "manager", ruth: "editor"}
    before = await administrator.team(team)
    assert (await administrator.cut_off(team, noam)).status_code == 204
    again = {dana: "manager", noam: "manager"}
    attempts = {
        "readTeam": (noam.get(team.path), NO_TEAM),
        "changeTeam": (team.send(noam, set_vault(everyone, id=shared.id, key=shared.id)), NO_TEAM),
        "inviteToTeam": (noam.post(f"{team.path}/invitations", email="x@example.test"), NO_TEAM),
        "announceEndOfAccess": (shared.notice(noam, ruth), NO_VAULT),
        "takeBackEndOfAccess": (shared.take_back(noam, ruth), NO_VAULT),
        "leaveTeam": (noam.post(f"{team.path}/leave"), NO_TEAM),
        "pullSharedRecords": (shared.pull(noam), NO_VAULT),
        "pushSharedRecords": (shared.push(noam, shared.record(noam)), NO_VAULT),
        "replaceSharedVaultKey": (
            shared.replace_key(noam, again, [shared.again(noam, known)], revision=1),
            NO_TEAM,
        ),
    }
    of_a_team = {
        route.operation_id
        for router in (teams.router, shared_vaults.router)
        for route in router.routes
        if isinstance(route, APIRoute) and ("{team_id}" in route.path or "{vault_id}" in route.path)
    }
    assert attempts.keys() == of_a_team
    for operation, (attempt, expected) in attempts.items():
        assert refusal(await attempt) == expected, operation
    sent_again = await noam.post(f"{team.path}/events", **team.log.example()[-1])
    assert refusal(sent_again) == NO_TEAM
    seen = await noam.overview()
    assert (seen["teams"], seen["received"], seen["sent"]) == ([], [], [])

    after = await administrator.team(team)
    cut = [m["cut_off_at"] for m in after["member_list"] if m["account_id"] == noam.account]
    assert abs(clock.now() - datetime.fromisoformat(cut[0])) < timedelta(minutes=5)
    for one in after["member_list"]:
        one["cut_off_at"] = None
    assert after == before
    assert (await shared.push(ruth, shared.record(ruth))).status_code == 200


async def test_a_cut_off_ends_only_that_team(shared, administrator, dana, noam):
    other = await OnServer.created(noam, "Other")
    await administrator.cut_off(shared.team, noam)
    assert [t["team_id"] for t in (await noam.overview())["teams"]] == [other.id]
    assert (await noam.client.get("/api/sync/records?since=0", headers=noam.auth)).status_code == 200


async def test_the_others_see_someone_cut_off_like_someone_who_left(shared, administrator, dana, noam):
    await administrator.cut_off(shared.team, noam)
    assert (await shared.team.people(dana))[noam.account] == (noam.email, "left")
    await administrator.take_back(shared.team, noam)
    assert (await shared.team.people(dana))[noam.account] == (noam.email, "active")


async def test_taking_a_cut_off_back_serves_the_team_again(shared, administrator, noam):
    before = await noam.overview()
    await administrator.cut_off(shared.team, noam)
    assert (await administrator.take_back(shared.team, noam)).status_code == 204
    assert await noam.overview() == before
    assert (await shared.push(noam, shared.record(noam))).status_code == 200
    assert (await noam.post(f"{shared.team.path}/invitations", email="x@example.test")).status_code == 201


async def test_a_cut_off_closes_the_invitations_that_nobody_can_finish(shared, administrator, noam, client, mail):
    lior, maya = await member(client, mail, "lior"), await member(client, mail, "maya")
    accepted, open_one = await shared.team.invite(noam, lior), await shared.team.invite(noam, maya)
    assert (await lior.post(f"/invitations/{accepted}/accept")).status_code == 204
    await administrator.cut_off(shared.team, noam)
    assert (await lior.overview())["received"] == (await maya.overview())["received"] == []
    not_found = (404, "team_invitation_not_found")
    assert refusal(await maya.post(f"/invitations/{open_one}/accept")) == not_found
    await administrator.take_back(shared.team, noam)
    assert (await noam.overview())["sent"] == (await maya.overview())["received"] == []


async def test_an_owner_who_is_cut_off_does_not_count_as_an_owner_who_stays(administrator, dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    await team.change(dana, about("add_owner", noam))
    assert (await administrator.cut_off(team, noam)).status_code == 204
    assert refusal(await team.send(dana, about("remove_owner", dana))) == (409, "team_last_owner")
    await team.change(dana, about("remove_owner", noam))
    await team.change(dana, about("remove_member", noam))


async def test_removing_someone_ends_the_cut_off(shared, administrator, dana, noam, ruth):
    await administrator.cut_off(shared.team, noam)
    assert refusal(await dana.post(f"{shared.team.path}/invitations", email=noam.email)) == (409, "team_member_exists")
    await take_off(shared, dana, noam, {dana: "manager", ruth: "editor"})
    [summary] = (await noam.overview())["teams"]
    assert (summary["vaults"], summary["people"], summary["notices"]) == ([], [], [])
    assert (await noam.get(shared.team.path)).json()["events"] == shared.team.log.example()
    assert refusal(await shared.pull(noam)) == NO_VAULT
    for change in (administrator.take_back, administrator.cut_off):
        assert refusal(await change(shared.team, noam)) == GONE
    assert (await administrator.get(f"/users/{noam.account}"))["teams"] == []

    first_joined = (await stored(shared.team, noam)).joined_at
    await shared.team.join(dana, noam)
    assert (await shared.team.people(noam))[noam.account] == (noam.email, "active")
    again = await stored(shared.team, noam)
    assert (again.cut_off_at, again.left_at, again.removed_by_event) == (None, None, None)
    assert again.joined_at > first_joined


async def test_someone_who_left_is_neither_cut_off_nor_brought_back(shared, administrator, ruth):
    assert (await ruth.post(f"{shared.team.path}/leave")).status_code == 204
    assert (await administrator.cut_off(shared.team, ruth)).status_code == 204
    assert (await administrator.take_back(shared.team, ruth)).status_code == 204
    row = await administrator.member(shared.team, ruth)
    assert (row["left_at"] is not None, row["cut_off_at"]) == (True, None)
    assert (await ruth.overview())["teams"] == []
    assert await log_of(shared.team, "team_member_cut_off", "team_member_cut_off_taken_back") == []


async def test_a_cut_off_outlasts_a_deletion_that_was_taken_back(shared, administrator, noam):
    await administrator.cut_off(shared.team, noam)
    async with engine.begin() as connection:
        await connection.execute(
            text("UPDATE accounts SET erase_at = now() + interval '1 day' WHERE id = :a"), {"a": noam.account}
        )
    assert (await administrator.post(f"/users/{noam.account}/restore")).status_code == 204
    assert (await noam.overview())["teams"] == []


async def test_who_is_not_in_the_team_cannot_be_cut_off(administrator, dana, noam):
    team, other = await OnServer.created(dana), await OnServer.created(noam)
    assert refusal(await administrator.cut_off(team, noam)) == GONE
    assert refusal(await administrator.post(f"/teams{team.path}/members/{'x' * 50}/cut-off")) == GONE
    assert refusal(await administrator.post(f"/teams/{'A' * 43}/members/{dana.account}/cut-off")) == GONE
    assert await log_of(team, "team_member_cut_off") == await log_of(other, "team_member_cut_off") == []


async def test_the_activity_log_names_who_was_cut_off_once_and_no_email_is_sent(shared, administrator, noam, mail):
    sent = len(mail.sent)
    for _ in range(2):
        await administrator.cut_off(shared.team, noam)
    for _ in range(2):
        await administrator.take_back(shared.team, noam)
    assert await log_of(shared.team, "team_member_cut_off", "team_member_cut_off_taken_back") == [
        ("admin", "operator", "team_member_cut_off", noam.email),
        ("admin", "operator", "team_member_cut_off_taken_back", noam.email),
    ]
    assert len(mail.sent) == sent


async def test_while_teams_are_off_an_administrator_still_sees_and_changes_them(shared, administrator, noam):
    async def switch(value):
        body = {"values": {"teams": value}}
        answer = await administrator.client.put("/api/admin/settings", json=body, headers=administrator.csrf)
        assert answer.status_code == 204

    await switch("off")
    listed, one = await administrator.get("/teams"), await administrator.team(shared.team)
    user = await administrator.get(f"/users/{noam.account}")
    assert (listed["teams_on"], one["teams_on"], user["teams_on"]) == (False, False, False)
    assert (len(listed["teams"]), len(one["member_list"]), len(user["teams"])) == (1, 3, 1)
    assert (await administrator.cut_off(shared.team, noam)).status_code == 204
    await switch("on")
    assert (await noam.overview())["teams"] == []


ATTEMPTS = {
    "read": (lambda s, by, other: by.get(s.team.path), NO_TEAM),
    "push": (lambda s, by, other: s.push(by, s.record(by)), NO_VAULT),
    "pull": (lambda s, by, other: s.pull(by), NO_VAULT),
    "invite": (lambda s, by, other: by.post(f"{s.team.path}/invitations", email="x@example.test"), NO_TEAM),
    "change": (
        lambda s, by, other: s.team.send(by, set_vault({by: "manager", other: "manager"}, id=s.id, key=s.id)),
        NO_TEAM,
    ),
    "notice": (lambda s, by, other: s.notice(by, other), NO_VAULT),
    "new key": (
        lambda s, by, other: s.replace_key(by, {by: "manager", other: "manager"}, [], revision=0),
        NO_TEAM,
    ),
    "leave": (lambda s, by, other: by.post(f"{s.team.path}/leave"), NO_TEAM),
}


@pytest.mark.parametrize("attempt", ATTEMPTS)
async def test_a_request_that_waits_on_the_cut_off_is_refused(shared, administrator, dana, noam, attempt):
    send, expected = ATTEMPTS[attempt]
    race = await in_order(
        LOCK_TEAM,
        {"t": shared.team.id},
        lambda: administrator.cut_off(shared.team, noam),
        lambda: send(shared, noam, dana),
    )
    assert race.queued, race
    assert (race.answers[0].status_code, refusal(race.answers[1])) == (204, expected), race
    assert (await stored(shared.team, noam)).left_at is None


async def test_an_overview_that_waits_on_the_cut_off_leaves_the_team_out(shared, administrator, noam):
    race = await in_order(
        LOCK_TEAM, {"t": shared.team.id}, lambda: administrator.cut_off(shared.team, noam), lambda: noam.get("")
    )
    assert (race.answers[1].status_code, race.answers[1].json()["teams"]) == (200, []), race


async def test_a_cut_off_that_waits_on_an_invitation_closes_it(shared, administrator, noam, ruth, client, mail):
    lior = await member(client, mail, "lior")
    race = await in_order(
        LOCK_TEAM,
        {"t": shared.team.id},
        lambda: noam.post(f"{shared.team.path}/invitations", email=lior.email),
        lambda: administrator.cut_off(shared.team, noam),
    )
    assert [a.status_code for a in race.answers] == [201, 204], race
    assert (await lior.overview())["received"] == []


@pytest.mark.parametrize("cut_off_first", [True, False])
async def test_accepting_during_the_cut_off_leaves_no_invitation_open(
    shared, administrator, noam, client, mail, cut_off_first
):
    lior = await member(client, mail, "lior")
    invitation = await shared.team.invite(noam, lior)
    requests = [
        lambda: administrator.cut_off(shared.team, noam),
        lambda: lior.post(f"/invitations/{invitation}/accept"),
    ]
    race = await in_order(LOCK_INVITATION, {"i": invitation}, *(requests if cut_off_first else requests[::-1]))
    assert [a.status_code for a in race.answers] == ([204, 404] if cut_off_first else [204, 204]), race
    async with async_session() as session:
        assert (await session.get(TeamInvitation, invitation)).closed_at is not None


async def test_a_cut_off_that_waits_on_leaving_changes_nothing(shared, administrator, ruth):
    race = await in_order(
        LOCK_TEAM,
        {"t": shared.team.id},
        lambda: ruth.post(f"{shared.team.path}/leave"),
        lambda: administrator.cut_off(shared.team, ruth),
    )
    assert [a.status_code for a in race.answers] == [204, 204], race
    row = await stored(shared.team, ruth)
    assert (row.left_at is not None, row.cut_off_at) == (True, None)


@pytest.mark.parametrize("change", ["cut_off", "take_back"])
async def test_a_change_that_waits_on_the_removal_is_refused(administrator, dana, noam, change):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    if change == "take_back":
        await administrator.cut_off(team, noam)
    race = await in_order(
        LOCK_TEAM,
        {"t": team.id},
        lambda: team.send(dana, about("remove_member", noam)),
        lambda: getattr(administrator, change)(team, noam),
    )
    assert (race.answers[0].status_code, refusal(race.answers[1])) == (204, GONE), race
    assert (await stored(team, noam)).cut_off_at is None


async def test_a_removal_that_waits_on_the_cut_off_ends_it(administrator, dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    race = await in_order(
        LOCK_TEAM,
        {"t": team.id},
        lambda: administrator.cut_off(team, noam),
        lambda: team.send(dana, about("remove_member", noam)),
    )
    assert [a.status_code for a in race.answers] == [204, 204], race
    row = await stored(team, noam)
    assert (row.cut_off_at, row.removed_by_event) == (None, 3)


async def test_two_cut_offs_at_once_are_one(shared, administrator, noam):
    race = await in_order(LOCK_TEAM, {"t": shared.team.id}, *[lambda: administrator.cut_off(shared.team, noam)] * 2)
    assert [a.status_code for a in race.answers] == [204, 204], race
    assert len(await log_of(shared.team, "team_member_cut_off")) == 1


async def test_members_from_before_the_update_stay_and_have_no_date(spare_database):
    await asyncio.to_thread(command.upgrade, make_config(), "0010")
    spare = create_async_engine(spare_database, poolclass=NullPool, hide_parameters=True)
    async with spare.begin() as connection:
        await connection.execute(text("INSERT INTO teams (id, created_by) VALUES ('t', 'a')"))
        await connection.execute(
            text("INSERT INTO team_members (team_id, account_id, left_at) VALUES ('t', 'a', NULL), ('t', 'b', now())")
        )
    await asyncio.to_thread(upgrade_to_head)
    async with spare.begin() as connection:
        rows = await connection.execute(
            text("SELECT account_id, joined_at, left_at IS NULL, cut_off_at FROM team_members ORDER BY account_id")
        )
        assert [tuple(row) for row in rows] == [("a", None, True, None), ("b", None, False, None)]
    await spare.dispose()
