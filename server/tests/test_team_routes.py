import asyncio
import base64
import hashlib
import json
import secrets
import uuid
from datetime import timedelta

import pytest
from nacl.public import PublicKey, SealedBox
from sqlalchemy import select, text

from app import clock, housekeeping, team_log, teams
from app.db import async_session, engine
from app.models import Account, AuditEntry, SharedRecord, SharedVaultKey, Team, TeamInvitation, TeamMember
from app.routers import shared_vaults
from tests.team_log_examples import Log, Person, about, add, b64, create, digest, set_vault
from tests.test_accounts import mail  # noqa: F401
from tests.test_admin import clean, panel, set_up  # noqa: F401
from tests.test_sync import signed_up


@pytest.fixture(autouse=True)
async def no_teams_left():
    yield
    async with engine.begin() as connection:
        await connection.execute(text("DELETE FROM teams"))


class Member(Person):
    def __init__(self, client, auth, name, account):
        super().__init__(name, account)
        self.client, self.auth, self.email = client, auth, f"{name}@example.test"

    async def get(self, path, **params):
        return await self.client.get(f"/api/teams{path}", headers=self.auth, params=params)

    async def post(self, path, **body):
        return await self.client.post(f"/api/teams{path}", headers=self.auth, json=body)

    async def overview(self):
        answer = await self.get("")
        assert answer.status_code == 200
        return answer.json()

    def sealed(self, key: bytes) -> str:
        return b64(SealedBox(PublicKey(self.receiving_key)).encrypt(key))


async def member(client, mail, name) -> Member:  # noqa: F811
    auth = await signed_up(client, mail, f"{name}@example.test")
    async with async_session() as session:
        account = await session.scalar(select(Account.id).where(Account.email == f"{name}@example.test"))
    one = Member(client, auth, name, account)
    answer = await client.put("/api/teams/keys", json=one.keys, headers=auth)
    assert answer.json()["account_id"] == account
    return one


@pytest.fixture
async def dana(client, mail):  # noqa: F811
    return await member(client, mail, "dana")


@pytest.fixture
async def noam(client, mail):  # noqa: F811
    return await member(client, mail, "noam")


@pytest.fixture
async def ruth(client, mail):  # noqa: F811
    return await member(client, mail, "ruth")


def refusal(answer) -> tuple[int, str]:
    return answer.status_code, answer.json()["error"]


class OnServer:
    def __init__(self, log: Log):
        self.log = log

    @classmethod
    async def created(cls, owner: Member, name="Operations"):
        log = Log().signed(
            owner,
            {
                "format": 1,
                "number": 1,
                "random": b64(secrets.token_bytes(32)),
                "account": owner.account,
                "change": {"type": "create_team", "name": name, **owner.keys},
            },
        )
        answer = await owner.post("", **log.example()[0])
        assert answer.status_code == 204, answer.json()
        return cls(log)

    @property
    def id(self) -> str:
        return b64(digest(self.log.events[0][0]))

    @property
    def path(self) -> str:
        return "/" + self.id.rstrip("=").replace("+", "-").replace("/", "_")

    async def summary(self, by: Member) -> dict:
        return next(team for team in (await by.overview())["teams"] if team["team_id"] == self.id)

    async def people(self, by: Member) -> dict:
        return {p["account_id"]: (p["email"], p["state"]) for p in (await self.summary(by))["people"]}

    async def send(self, by: Member, change: dict, sealed_keys: dict | None = None):
        log = self.log.then(by, change)
        answer = await by.post(f"{self.path}/events", **log.example()[-1], sealed_keys=sealed_keys or {})
        if answer.status_code == 204:
            self.log = log
        return answer

    async def change(self, by: Member, change: dict, **keys: str):
        answer = await self.send(by, change, keys)
        assert answer.status_code == 204, answer.json()

    async def invite(self, by: Member, person: Member) -> str:
        answer = await by.post(f"{self.path}/invitations", email=person.email)
        assert answer.status_code == 201, answer.json()
        return answer.json()["id"]

    async def join(self, by: Member, person: Member):
        invitation = await self.invite(by, person)
        assert (await person.post(f"/invitations/{invitation}/accept")).status_code == 204
        await self.change(by, add(person))

    async def new_vault(self, by: Member, access: dict) -> SharedVault:
        one = SharedVault(self, str(uuid.uuid4()))
        change = create(access, id=one.id, key=one.id)
        answer = await self.send(by, change, one.sealed_to(access))
        assert answer.status_code == 204, answer.json()
        return one


class SharedVault:
    def __init__(self, team: OnServer, id: str):
        self.team, self.id, self.key = team, id, secrets.token_bytes(32)
        self.keys_sent = set()

    def sealed_to(self, people) -> dict:
        keys = {person.account: person.sealed(self.key) for person in people}
        self.keys_sent |= set(keys.values())
        return keys

    def record(self, by: Member, id=None, version=1, deleted=False, generation=1, ct=None, **other) -> dict:
        record = {
            "id": id or str(uuid.uuid4()),
            "version": version,
            "deleted": deleted,
            "nonce": b64(secrets.token_bytes(24)),
            "ct": ct or b64(secrets.token_bytes(48)),
        }
        content = b64(hashlib.blake2b(base64.b64decode(record["ct"]), digest_size=32).digest())
        signed = "|".join(
            str(part)
            for part in (
                "tildeck:shared-record-signature:v1",
                self.team.id,
                self.id,
                generation,
                record["id"],
                version,
                int(deleted),
                by.account,
                record["nonce"],
                content,
            )
        )
        return record | {"signature": b64(by.signing.sign(signed.encode()).signature)} | other

    async def push(self, by: Member, *changes, generation=1):
        return await by.client.post(
            f"/api/sync/vaults/{self.id}/records",
            json={"generation": generation, "changes": changes},
            headers=by.auth,
        )

    async def notice(self, by: Member, about: Member, *, stays_as_reader=False):
        path = f"/api/teams{self.team.path}/vaults/{self.id}/notices/{about.account}"
        return await by.client.put(path, json={"stays_as_reader": stays_as_reader}, headers=by.auth)

    async def take_back(self, by: Member, about: Member):
        path = f"/api/teams{self.team.path}/vaults/{self.id}/notices/{about.account}"
        return await by.client.delete(path, headers=by.auth)

    def again(self, by: Member, record: dict, generation=2) -> dict:
        return self.record(by, record["id"], record["version"], record["deleted"], generation)

    async def replace_key(self, by: Member, access: dict, records: list, *, revision, generation=2, **other):
        self.key = secrets.token_bytes(32)
        change = set_vault(access, id=self.id, generation=generation, key=f"{self.id} {generation}")
        log = self.team.log.then(by, change)
        body = {**log.example()[-1], "sealed_keys": self.sealed_to(access), "revision": revision, "records": records}
        answer = await by.client.put(f"/api/sync/vaults/{self.id}/key", json=body | other, headers=by.auth)
        if answer.status_code == 204:
            self.team.log = log
        return answer

    async def pull(self, by: Member, since=0):
        return await by.client.get(f"/api/sync/vaults/{self.id}/records?since={since}", headers=by.auth)


async def test_two_people_share_a_vault_from_the_invitation_to_the_records(dana, noam, mail):  # noqa: F811
    team = await OnServer.created(dana)
    invitation = await team.invite(dana, noam)
    [received] = (await noam.overview())["received"]
    assert received["team_id"] == team.id and received["team_name"] == "Operations"
    assert received["invited_by"] == {"account_id": dana.account, "email": dana.email, **dana.keys}
    assert (await dana.overview())["sent"][0]["accepted_by"] is None

    assert (await noam.post(f"/invitations/{invitation}/accept")).status_code == 204
    [sent] = (await dana.overview())["sent"]
    assert sent["accepted_by"] == {"account_id": noam.account, **noam.keys}
    await team.change(dana, add(noam))
    shared = await team.new_vault(dana, {dana: "manager", noam: "editor"})

    seen = await noam.overview()
    assert (seen["received"], (await dana.overview())["sent"]) == ([], [])
    [summary] = seen["teams"]
    assert (summary["team_id"], summary["number"]) == (team.id, 3)
    assert summary["head"] == b64(digest(team.log.events[-1][0]))
    [cursor] = summary["vaults"]
    assert (cursor["vault_id"], cursor["generation"], cursor["revision"]) == (shared.id, 1, 0)

    assert summary["notices"] == []
    assert (await noam.get(team.path)).json()["events"] == team.log.example()
    assert {(p["account_id"], p["email"], p["state"]) for p in summary["people"]} == {
        (dana.account, dana.email, "active"),
        (noam.account, noam.email, "active"),
    }
    assert (await noam.get(team.path, after=2)).json()["events"] == team.log.example()[2:]

    change = shared.record(noam)
    pushed = (await shared.push(noam, change)).json()
    assert pushed == {"accepted": [{"id": change["id"], "version": 1, "revision": 1}], "conflicts": [], "revision": 1}
    pulled = (await shared.pull(dana)).json()
    assert pulled == {
        "generation": 1,
        "records": [change | {"author": noam.account, "revision": 1}],
        "revision": 1,
        "more": False,
    }
    subjects = [m.subject for m in mail.sent if m.to == noam.email]
    assert subjects[-2:] == ["You were invited to a team in Tildeck", "You were added to a team in Tildeck"]


async def test_a_request_whose_answer_was_lost_can_be_sent_again(dana):
    team = await OnServer.created(dana)
    assert (await dana.post("", **team.log.example()[0])).status_code == 204
    await team.change(dana, {"type": "rename_team", "name": "Ours"})
    await team.change(dana, {"type": "rename_team", "name": "Theirs"})
    again = await dana.post(f"{team.path}/events", **team.log.example()[1])
    assert again.status_code == 204
    assert (await dana.overview())["teams"][0]["number"] == 3


async def test_only_one_of_two_changes_at_once_is_taken(dana):
    team = await OnServer.created(dana)
    answers = await asyncio.gather(
        *(team.send(dana, {"type": "rename_team", "name": name}) for name in ("One", "Two", "Three"))
    )
    assert sorted(answer.status_code for answer in answers) == [204, 409, 409]
    assert {refusal(answer) for answer in answers if answer.status_code == 409} == {(409, "team_changed")}


async def test_a_change_that_breaks_a_rule_is_refused_and_changes_nothing(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    before = (await dana.get(team.path)).json()
    for by, change in (
        (noam, {"type": "rename_team", "name": "Mine"}),
        (dana, about("remove_owner", dana)),
        (dana, {"type": "rename_team", "name": "x" * 201}),
    ):
        assert refusal(await team.send(by, change)) == (422, "team_event_refused")
    signed_by_dana = team.log.then(dana, {"type": "rename_team", "name": "Hers"}).example()[-1]
    assert refusal(await noam.post(f"{team.path}/events", **signed_by_dana)) == (422, "team_event_refused")
    for broken in ("?", b64(b"{}"), ""):
        answer = await dana.post(f"{team.path}/events", **signed_by_dana | {"event": broken})
        assert answer.status_code == 422
    assert (await dana.get(team.path)).json() == before


async def test_a_team_needs_the_published_keys_of_its_creator(client, mail, dana, noam):  # noqa: F811
    log = Log.created(by=dana)
    assert refusal(await noam.post("", **log.example()[0])) == (422, "team_event_refused")
    other = Person("someone", dana.account)
    log = Log.created(by=other)
    assert refusal(await dana.post("", **log.example()[0])) == (422, "team_event_refused")
    auth = await signed_up(client, mail, "new@example.test")
    async with async_session() as session:
        account = await session.scalar(select(Account.id).where(Account.email == "new@example.test"))
    new = Member(client, auth, "new", account)
    log = Log.created(by=new)
    assert refusal(await new.post("", **log.example()[0])) == (409, "member_keys_missing")


async def test_an_account_creates_at_most_ten_teams_that_exist(dana):
    created = [await OnServer.created(dana, f"Team {number}") for number in range(10)]
    with pytest.raises(AssertionError):
        await OnServer.created(dana)
    await created[0].change(dana, {"type": "delete_team"})
    await OnServer.created(dana)


async def test_strangers_and_teams_that_do_not_exist_look_the_same(dana, noam):
    team = await OnServer.created(dana)
    shared = await team.new_vault(dana, {dana: "manager"})
    missing = "/" + "A" * 43
    for path in (team.path, missing):
        assert refusal(await noam.get(path)) == (404, "team_not_found")
        assert refusal(await noam.post(f"{path}/invitations", email="x@example.test")) == (404, "team_not_found")
        assert refusal(await noam.post(f"{path}/events", **team.log.example()[-1])) == (404, "team_not_found")
    for id in (shared.id, str(uuid.uuid4())):
        other = SharedVault(team, id)
        assert refusal(await other.pull(noam)) == (404, "shared_vault_not_found")
        assert refusal(await other.push(noam, other.record(noam))) == (404, "shared_vault_not_found")


async def test_an_invitation_never_says_whether_the_address_has_an_account(dana, noam, mail):  # noqa: F811
    team = await OnServer.created(dana)
    known = await dana.post(f"{team.path}/invitations", email=noam.email.upper())
    unknown = await dana.post(f"{team.path}/invitations", email="nobody@example.test")
    assert known.status_code == unknown.status_code == 201
    assert known.json().keys() == unknown.json().keys()
    assert known.json()["accepted_by"] is unknown.json()["accepted_by"] is None
    assert [m.to for m in mail.sent if "invited" in m.subject] == [noam.email]
    assert refusal(await dana.post(f"{team.path}/invitations", email="nowhere")) == (422, "invalid_email")
    assert refusal(await dana.post(f"{team.path}/invitations", email=dana.email)) == (409, "team_member_exists")


async def test_an_invitation_is_for_its_address_and_for_seven_days(dana, noam, ruth, monkeypatch):
    team = await OnServer.created(dana)
    invitation = await team.invite(dana, noam)
    assert (await ruth.overview())["received"] == []
    not_found = (404, "team_invitation_not_found")
    assert refusal(await ruth.post(f"/invitations/{invitation}/accept")) == not_found
    now = clock.now()
    monkeypatch.setattr(clock, "now", lambda: now + timedelta(days=7, minutes=1))
    assert (await noam.overview())["received"] == []
    assert refusal(await noam.post(f"/invitations/{invitation}/accept")) == not_found
    await housekeeping.forget_expired()
    async with async_session() as session:
        assert (await session.scalars(select(TeamInvitation))).all() == []


async def test_an_accepted_invitation_waits_for_the_person_who_sent_it(dana, noam, monkeypatch):
    team = await OnServer.created(dana)
    invitation = await team.invite(dana, noam)
    assert (await noam.post(f"/invitations/{invitation}/accept")).status_code == 204
    assert (await noam.post(f"/invitations/{invitation}/accept")).status_code == 204
    now = clock.now()
    monkeypatch.setattr(clock, "now", lambda: now + timedelta(days=30))
    await housekeeping.forget_expired()
    assert (await noam.overview())["received"][0]["accepted"]
    await team.change(dana, add(noam))


async def test_only_the_person_whose_invitation_was_accepted_adds_the_member(dana, noam, ruth):
    team = await OnServer.created(dana)
    not_found = (404, "team_invitation_not_found")
    assert refusal(await team.send(dana, add(ruth))) == not_found
    await team.join(dana, noam)
    await team.new_vault(dana, {dana: "manager", noam: "manager"})
    invitation = await team.invite(noam, ruth)
    assert refusal(await team.send(noam, add(ruth))) == not_found
    assert (await ruth.post(f"/invitations/{invitation}/accept")).status_code == 204
    assert refusal(await team.send(dana, add(ruth))) == not_found
    other_keys = Person("someone else", ruth.account)
    assert refusal(await team.send(noam, add(other_keys))) == (422, "team_event_refused")
    await team.change(noam, add(ruth))


async def test_joining_closes_the_other_invitations_of_the_same_person(shared, dana, noam, client, mail):  # noqa: F811
    lior = await member(client, mail, "lior")
    await shared.team.invite(noam, lior)
    await shared.team.join(dana, lior)
    assert (await lior.overview())["received"] == (await noam.overview())["sent"] == []


async def test_leaving_closes_the_invitations_that_nobody_can_finish(shared, noam, client, mail):  # noqa: F811
    lior, maya = await member(client, mail, "lior"), await member(client, mail, "maya")
    accepted = await shared.team.invite(noam, lior)
    assert (await lior.post(f"/invitations/{accepted}/accept")).status_code == 204
    await shared.team.invite(noam, maya)
    assert (await noam.post(f"{shared.team.path}/leave")).status_code == 204
    assert (await lior.overview())["received"] == (await maya.overview())["received"] == []


async def test_removing_someone_closes_the_invitations_they_sent(shared, dana, noam, ruth, client, mail):  # noqa: F811
    lior = await member(client, mail, "lior")
    accepted = await shared.team.invite(noam, lior)
    assert (await lior.post(f"/invitations/{accepted}/accept")).status_code == 204
    access = {dana: "manager", ruth: "editor"}
    assert (await shared.replace_key(dana, access, [], revision=0)).status_code == 204
    await shared.team.change(dana, about("remove_member", noam))
    assert (await noam.overview())["sent"] == (await lior.overview())["received"] == []


async def test_a_member_without_a_vault_to_manage_cannot_invite(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    answer = await noam.post(f"{team.path}/invitations", email="x@example.test")
    assert refusal(answer) == (403, "team_role_required")


async def test_an_account_sends_at_most_fifty_invitations_a_day(dana, monkeypatch):
    team = await OnServer.created(dana)
    for number in range(50):
        answer = await dana.post(f"{team.path}/invitations", email=f"a{number}@example.test")
        assert answer.status_code == 201
    assert refusal(await dana.post(f"{team.path}/invitations", email="b@example.test")) == (429, "rate_limited")
    now = clock.now()
    monkeypatch.setattr(clock, "now", lambda: now + timedelta(days=1, minutes=1))
    assert (await dana.post(f"{team.path}/invitations", email="b@example.test")).status_code == 201


async def test_a_vault_needs_a_sealed_key_for_everyone_it_newly_names(dana, noam, ruth):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    await team.join(dana, ruth)
    refused = (422, "team_event_refused")
    one = SharedVault(team, str(uuid.uuid4()))
    two = {dana: "manager", noam: "reader"}
    for keys in ({}, one.sealed_to([dana]), one.sealed_to([dana, noam, ruth])):
        assert refusal(await team.send(dana, create(two, id=one.id), keys)) == refused
    await team.change(dana, create(two, id=one.id), **one.sealed_to(two))
    three = two | {ruth: "editor"}
    for keys in ({}, one.sealed_to([noam, ruth])):
        assert refusal(await team.send(dana, set_vault(three, id=one.id), keys)) == refused
    await team.change(dana, set_vault(three, id=one.id), **one.sealed_to([ruth]))
    [cursor] = (await ruth.overview())["teams"][0]["vaults"]
    assert cursor["vault_id"] == one.id
    new_key = set_vault(three, id=one.id, generation=2, key="two")
    assert refusal(await team.send(dana, new_key, one.sealed_to(three))) == refused
    assert refusal(await team.send(dana, {"type": "rename_team", "name": "x"}, one.sealed_to([dana]))) == refused


async def test_a_vault_id_of_another_team_is_refused(dana, noam):
    shared = await (await OnServer.created(dana)).new_vault(dana, {dana: "manager"})
    other = await OnServer.created(noam)
    answer = await other.send(noam, create({noam: "manager"}, id=shared.id), shared.sealed_to([noam]))
    assert refusal(answer) == (422, "team_event_refused")


async def test_the_last_owner_who_can_still_sign_in_stays_an_owner(client, dana, noam, panel, monkeypatch):  # noqa: F811
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    await team.change(dana, about("add_owner", noam))
    csrf, _ = await set_up(panel, monkeypatch)
    disabled = await panel.post(f"/api/admin/users/{noam.account}/disable", headers=csrf)
    assert disabled.status_code == 204
    assert refusal(await team.send(dana, about("remove_owner", dana))) == (409, "team_last_owner")
    assert await team.people(dana) == {dana.account: (dana.email, "active"), noam.account: (noam.email, "disabled")}
    await panel.post(f"/api/admin/users/{noam.account}/enable", headers=csrf)
    await team.change(dana, about("remove_owner", dana))


async def test_someone_who_was_removed_reads_the_list_up_to_that_event(dana, noam, mail):  # noqa: F811
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    await team.change(dana, about("remove_member", noam))
    until_removed = team.log.example()
    await team.change(dana, {"type": "rename_team", "name": "Later"})
    [summary] = (await noam.overview())["teams"]
    assert (summary["number"], summary["head"]) == (3, b64(digest(team.log.events[2][0])))
    page = (await noam.get(team.path)).json()
    assert (page["events"], page["number"], summary["people"]) == (until_removed, 3, [])
    assert (await noam.get(team.path, after=3)).json()["events"] == []
    assert refusal(await noam.post(f"{team.path}/invitations", email="x@example.test")) == (404, "team_not_found")
    assert mail.sent[-1].to == noam.email and "removed" in mail.sent[-1].subject

    await team.join(dana, noam)
    assert (await noam.get(team.path)).json()["events"] == team.log.example()


async def test_deleting_a_vault_and_a_team_deletes_the_records_and_keys(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    first = await team.new_vault(dana, {dana: "manager", noam: "editor"})
    second = await team.new_vault(dana, {dana: "manager"})
    assert (await first.push(noam, first.record(noam))).status_code == 200
    assert (await second.push(dana, second.record(dana))).status_code == 200

    async def left():
        async with async_session() as session:
            return [set(await session.scalars(select(t.vault_id))) for t in (SharedRecord, SharedVaultKey)]

    await team.change(dana, {"type": "delete_vault", "vault": first.id})
    assert await left() == [{second.id}, {second.id}]
    assert refusal(await first.pull(noam)) == (404, "shared_vault_not_found")
    await team.change(dana, {"type": "delete_team"})
    assert await left() == [set(), set()]
    assert (await noam.get(team.path)).json()["events"] == team.log.example()
    assert refusal(await dana.post(f"{team.path}/invitations", email="x@example.test"))[0] == 403


async def test_what_a_deleted_account_wrote_stays(client, dana, noam, panel, monkeypatch):  # noqa: F811
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    shared = await team.new_vault(dana, {dana: "manager", noam: "editor"})
    assert (await shared.push(noam, shared.record(noam))).status_code == 200
    csrf, _ = await set_up(panel, monkeypatch)
    assert (await panel.delete(f"/api/admin/users/{noam.account}", headers=csrf)).status_code == 204
    assert (await shared.pull(dana)).json()["records"][0]["author"] == noam.account
    assert (await team.people(dana))[noam.account] == (None, "deleted")


async def test_a_reader_reads_and_an_editor_writes(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    shared = await team.new_vault(dana, {dana: "manager", noam: "reader"})
    assert (await shared.push(dana, shared.record(dana))).status_code == 200
    assert len((await shared.pull(noam)).json()["records"]) == 1
    assert refusal(await shared.push(noam, shared.record(noam))) == (403, "team_role_required")


async def test_a_record_is_taken_only_with_the_signature_of_the_sender_over_every_part(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    shared = await team.new_vault(dana, {dana: "manager", noam: "editor"})
    other = await team.new_vault(dana, {dana: "manager", noam: "editor"})
    good = shared.record(noam)
    forged = [
        shared.record(dana),
        other.record(noam),
        shared.record(noam, generation=2),
        *(
            good | changed
            for changed in (
                {"id": str(uuid.uuid4())},
                {"version": 2},
                {"deleted": True},
                {"nonce": b64(secrets.token_bytes(24))},
                {"ct": b64(secrets.token_bytes(48))},
                {"signature": b64(secrets.token_bytes(64))},
            )
        ),
    ]
    for change in forged:
        assert refusal(await shared.push(noam, change)) == (422, "invalid_request")
    assert refusal(await shared.push(noam, good, good)) == (422, "invalid_request")
    assert refusal(await shared.push(noam, good, generation=2)) == (409, "shared_vault_changed")
    assert (await shared.pull(noam)).json()["records"] == []
    assert (await shared.push(noam, good)).status_code == 200


async def test_an_older_version_is_answered_with_the_current_record(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    shared = await team.new_vault(dana, {dana: "manager", noam: "editor"})
    first = shared.record(dana)
    await shared.push(dana, first)
    [conflict] = (await shared.push(noam, shared.record(noam, id=first["id"]))).json()["conflicts"]
    assert conflict["current"] == first | {"author": dana.account, "revision": 1}
    deletion = shared.record(noam, id=first["id"], version=2, deleted=True)
    ahead = shared.record(noam, version=5)
    answer = (await shared.push(noam, deletion, ahead)).json()
    assert [a["version"] for a in answer["accepted"]] == [2]
    assert answer["conflicts"] == [{"id": ahead["id"], "reason": "version_conflict", "current": None}]
    assert (await shared.pull(dana, since=1)).json()["records"] == [deletion | {"author": noam.account, "revision": 2}]


async def test_devices_that_write_at_once_get_other_revisions(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    shared = await team.new_vault(dana, {dana: "manager", noam: "editor"})
    answers = await asyncio.gather(
        *(shared.push(by, shared.record(by), shared.record(by)) for by in (dana, noam, dana, noam))
    )
    revisions = [a["revision"] for answer in answers for a in answer.json()["accepted"]]
    assert sorted(revisions) == list(range(1, 9))


async def test_a_vault_grows_up_to_its_limit_and_can_always_shrink(dana, monkeypatch):
    team = await OnServer.created(dana)
    shared = await team.new_vault(dana, {dana: "manager"})
    large = b64(bytes(3000))
    records = [shared.record(dana, ct=large) for _ in range(3)]
    as_sent = sum(len(json.dumps(record, separators=(",", ":"))) for record in records)
    monkeypatch.setattr(shared_vaults, "VAULT_BYTES", as_sent)
    assert (await shared.push(dana, *records)).status_code == 200
    assert refusal(await shared.push(dana, shared.record(dana))) == (409, "shared_vault_full")
    larger = shared.record(dana, id=records[0]["id"], version=2, ct=b64(bytes(3003)))
    assert refusal(await shared.push(dana, larger)) == (409, "shared_vault_full")
    assert len((await shared.pull(dana)).json()["records"]) == 3
    monkeypatch.setattr(shared_vaults, "VAULT_BYTES", as_sent // 3)
    smaller = shared.record(dana, id=records[0]["id"], version=2, deleted=True)
    assert (await shared.push(dana, smaller)).status_code == 200


async def test_a_long_vault_is_read_in_pages(dana, monkeypatch):
    team = await OnServer.created(dana)
    shared = await team.new_vault(dana, {dana: "manager"})
    records = [shared.record(dana, ct=b64(bytes(3000))) for _ in range(5)]
    await shared.push(dana, *records)
    monkeypatch.setattr(shared_vaults, "ANSWER_BYTES", 2 * 4400)
    seen, since, pages = [], 0, 0
    while True:
        page = (await shared.pull(dana, since)).json()
        seen += [record["id"] for record in page["records"]]
        since, pages = page["revision"], pages + 1
        if not page["more"]:
            break
    assert (seen, pages, since) == ([record["id"] for record in records], 3, 5)


async def test_a_device_reads_a_team_as_it_is_between_two_changes(dana, noam):
    team = await OnServer.created(dana)
    shared = await team.new_vault(dana, {dana: "manager"})
    await shared.push(dana, shared.record(dana))
    async with async_session() as session:
        await teams.locked_team(session, team.id, to_change=True)
        reading = [asyncio.create_task(read) for read in (shared.pull(dana), dana.overview(), team.invite(dana, noam))]
        assert not (await asyncio.wait(reading, timeout=0.3))[0]
        await session.commit()
    page = (await reading[0]).json()
    assert (len(page["records"]), page["revision"]) == (1, 1)
    await asyncio.gather(*reading[1:])


async def test_turning_teams_off_answers_nothing_and_deletes_nothing(dana, panel, monkeypatch):  # noqa: F811
    team = await OnServer.created(dana)
    shared = await team.new_vault(dana, {dana: "manager"})
    record = shared.record(dana)
    await shared.push(dana, record)
    before = await dana.overview()
    csrf, _ = await set_up(panel, monkeypatch)

    async def switch(value):
        answer = await panel.put("/api/admin/settings", json={"values": {"teams": value}}, headers=csrf)
        assert answer.status_code == 204

    await switch("off")
    off = (403, "teams_disabled")
    for answer in (
        await dana.get(""),
        await dana.get(team.path),
        await dana.post(f"{team.path}/invitations", email="x@example.test"),
        await team.send(dana, {"type": "rename_team", "name": "x"}),
        await shared.pull(dana),
        await shared.push(dana, shared.record(dana)),
    ):
        assert refusal(answer) == off
    await switch("on")
    assert await dana.overview() == before
    assert (await shared.pull(dana)).json()["records"][0]["id"] == record["id"]


async def test_the_activity_log_shows_who_got_access_and_never_a_key(dana, noam):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    shared = await team.new_vault(dana, {dana: "manager", noam: "reader"})
    await team.change(dana, set_vault({dana: "manager", noam: "editor"}, id=shared.id, key=shared.id))
    async with async_session() as session:
        rows = (
            await session.scalars(select(AuditEntry).where(AuditEntry.entity_id == team.id).order_by(AuditEntry.id))
        ).all()
    assert [(row.actor, row.action) for row in rows] == [
        (dana.email, "team_created"),
        (dana.email, "team_invitation_sent"),
        (noam.email, "team_invitation_accepted"),
        (dana.email, "team_member_added"),
        (dana.email, "shared_vault_created"),
        (dana.email, "shared_vault_access_changed"),
    ]
    assert rows[-1].old_value == f"{noam.email}: reader"
    assert rows[-1].new_value == f"{shared.id}: {noam.email}: editor"
    written = " ".join(f"{row.old_value} {row.new_value}" for row in rows)
    assert not [key for key in (dana.keys["signing_key"], b64(shared.key), *shared.keys_sent) if key in written]


async def test_the_state_in_memory_is_the_state_of_the_database(dana):
    team = await OnServer.created(dana)
    await team.change(dana, {"type": "rename_team", "name": "Ours"})
    refused = await team.send(dana, about("remove_owner", dana))
    assert refused.status_code == 422
    async with async_session() as session:
        remembered = await teams.replayed(session, team.id)
        teams._replayed.clear()
        assert await teams.replayed(session, team.id) == remembered
        assert await session.scalar(select(Team.deleted_at).where(Team.id == team.id)) is None
    assert remembered.head == team_log.digest(team.log.events[-1][0])


async def test_what_is_remembered_gives_way_to_another_history_of_the_same_length(dana):
    team = await OnServer.created(dana)
    restored = OnServer(Log(team.log.events[:1]))
    await team.change(dana, {"type": "rename_team", "name": "Before"})
    async with async_session() as session:
        remembered = await teams.replayed(session, team.id)
        await session.execute(text("DELETE FROM teams"))
        await session.commit()
    assert (await dana.post("", **restored.log.example()[0])).status_code == 204
    await restored.change(dana, {"type": "rename_team", "name": "After"})

    teams._replayed[team.id] = remembered
    async with async_session() as session:
        now = await teams.replayed(session, team.id)
    assert now.number == remembered.number
    assert now.head == team_log.digest(restored.log.events[-1][0]) != remembered.head


async def test_a_team_created_again_after_it_was_erased_starts_from_its_first_event(dana):
    team = await OnServer.created(dana)
    first = Log(team.log.events[:1])
    for name in ("Two", "Three", "Four"):
        await team.change(dana, {"type": "rename_team", "name": name})
    async with async_session() as session:
        assert (await teams.replayed(session, team.id)).number == 4
        await session.execute(text("DELETE FROM teams"))
        await session.commit()

    assert (await dana.post("", **first.example()[0])).status_code == 204

    assert refusal(await team.send(dana, {"type": "rename_team", "name": "Five"})) == (409, "team_changed")
    async with async_session() as session:
        assert (await teams.replayed(session, team.id)).number == 1


@pytest.fixture
async def shared(dana, noam, ruth):
    team = await OnServer.created(dana)
    await team.join(dana, noam)
    await team.join(dana, ruth)
    return await team.new_vault(dana, {dana: "manager", noam: "manager", ruth: "editor"})


async def test_a_member_loses_a_vault_and_the_others_go_on_with_a_new_key(shared, dana, noam, ruth):
    live, gone = shared.record(ruth), shared.record(noam)
    await shared.push(ruth, live)
    await shared.push(noam, gone)
    gone = shared.record(noam, gone["id"], version=2, deleted=True)
    await shared.push(noam, gone)
    before = (await shared.pull(dana)).json()

    assert (await shared.notice(dana, ruth)).status_code == 204
    assert refusal(await shared.push(ruth, shared.record(ruth))) == (403, "team_role_required")
    [notice] = (await shared.team.summary(noam))["notices"]
    assert (notice["account_id"], notice["given_by"]) == (ruth.account, dana.account)

    records = [shared.again(noam, record) for record in (live, gone)]
    two = {dana: "manager", noam: "manager"}
    assert (await shared.replace_key(noam, two, records, revision=before["revision"])).status_code == 204
    after = (await shared.pull(dana)).json()
    assert (after["generation"], after["revision"]) == (2, before["revision"] + 2)
    assert [{k: r[k] for k in records[0]} for r in after["records"]] == records
    assert {r["author"] for r in after["records"]} == {noam.account}
    summary = await shared.team.summary(noam)
    assert (summary["notices"], summary["vaults"][0]["generation"]) == ([], 2)
    assert refusal(await shared.pull(ruth)) == (404, "shared_vault_not_found")
    assert (await shared.team.summary(ruth))["vaults"] == []
    assert (await ruth.get(shared.team.path)).json()["events"] == shared.team.log.example()
    assert (await shared.push(dana, shared.record(dana, generation=2), generation=2)).status_code == 200
    assert refusal(await shared.push(dana, shared.record(dana))) == (409, "shared_vault_changed")


async def test_an_editor_becomes_a_reader(shared, dana, noam, ruth):
    assert (await shared.notice(dana, ruth, stays_as_reader=True)).status_code == 204
    assert (await shared.pull(ruth)).status_code == 200
    roles = {dana: "manager", noam: "manager", ruth: "reader"}
    assert (await shared.replace_key(dana, roles, [], revision=0)).status_code == 204
    assert (await shared.notice(noam, ruth, stays_as_reader=True)).status_code == 204
    assert (await shared.team.summary(dana))["notices"] == []
    assert (await shared.pull(ruth)).json()["generation"] == 2


async def test_a_notice_stands_until_the_person_really_lost_the_access(shared, dana, noam, ruth):
    await shared.notice(dana, ruth)
    roles = {dana: "manager", noam: "manager", ruth: "reader"}
    assert (await shared.replace_key(dana, roles, [], revision=0)).status_code == 204
    assert len((await shared.team.summary(dana))["notices"]) == 1


async def test_a_new_key_is_refused_when_anything_changed_since_it_was_prepared(shared, dana, noam, ruth):
    first, second = shared.record(ruth), shared.record(ruth)
    await shared.push(ruth, first, second)
    two = {dana: "manager", noam: "manager"}
    good = [shared.again(dana, first), shared.again(dana, second)]
    unknown = shared.record(dana, generation=2)
    newer = shared.record(dana, first["id"], version=2, generation=2)
    deleted = shared.record(dana, first["id"], deleted=True, generation=2)
    changed = (409, "shared_vault_changed")
    assert refusal(await shared.replace_key(dana, two, good, revision=1)) == changed
    for wrong in (unknown, newer, deleted):
        assert refusal(await shared.replace_key(dana, two, [wrong, good[1]], revision=2)) == changed
    invalid = (422, "invalid_request")
    assert refusal(await shared.replace_key(dana, two, [good[0], good[0]], revision=2)) == invalid
    old_signature = shared.again(dana, first, generation=1)
    assert refusal(await shared.replace_key(dana, two, [old_signature], revision=2)) == invalid
    assert refusal(await shared.replace_key(dana, two, [shared.again(noam, first)], revision=2)) == invalid
    refused = (422, "team_event_refused")
    assert refusal(await shared.replace_key(dana, two, good, revision=2, sealed_keys={})) == refused
    assert refusal(await shared.replace_key(dana, two, good, revision=2, generation=1)) == refused
    page = (await shared.pull(ruth)).json()
    assert (page["generation"], [r["id"] for r in page["records"]]) == (1, [first["id"], second["id"]])
    assert (await shared.replace_key(dana, two, good[:1], revision=2)).status_code == 204
    assert [r["id"] for r in (await shared.pull(noam)).json()["records"]] == [first["id"]]


async def test_a_new_key_whose_answer_was_lost_can_be_sent_again(shared, dana, noam):
    two = {dana: "manager", noam: "manager"}
    assert (await shared.replace_key(dana, two, [], revision=0)).status_code == 204
    event = shared.team.log.example()[-1]
    body = {**event, "sealed_keys": shared.sealed_to(two), "revision": 0, "records": []}
    again = await dana.client.put(f"/api/sync/vaults/{shared.id}/key", json=body, headers=dana.auth)
    assert again.status_code == 204
    assert (await shared.team.summary(dana))["number"] == len(shared.team.log.events)


async def test_a_change_that_arrives_during_a_new_key_is_kept_or_refused_and_never_lost(shared, dana, noam, ruth):
    record = shared.record(ruth)
    replaced, pushed = await asyncio.gather(
        shared.replace_key(dana, {dana: "manager", noam: "manager", ruth: "editor"}, [], revision=0),
        shared.push(ruth, record),
    )
    kept = [r["id"] for r in (await shared.pull(dana)).json()["records"]]
    if replaced.status_code == 204:
        assert (refusal(pushed), kept) == ((409, "shared_vault_changed"), [])
    else:
        assert (refusal(replaced), pushed.status_code, kept) == ((409, "shared_vault_changed"), 200, [record["id"]])


async def test_who_may_announce_and_take_back_the_end_of_access(shared, dana, noam, ruth):
    role = (403, "team_role_required")
    assert refusal(await shared.notice(ruth, noam)) == role
    assert refusal(await shared.notice(noam, dana)) == role
    assert (await shared.notice(dana, noam)).status_code == 204
    assert refusal(await shared.notice(noam, ruth)) == role
    assert refusal(await shared.take_back(noam, noam)) == role
    answer = await shared.replace_key(noam, {dana: "manager", noam: "manager"}, [], revision=0)
    assert refusal(answer) == role
    access = {dana: "manager", noam: "manager", ruth: "manager"}
    assert refusal(await shared.team.send(noam, set_vault(access, id=shared.id, key=shared.id))) == role
    assert (await shared.take_back(dana, noam)).status_code == 204
    assert (await shared.push(noam, shared.record(noam))).status_code == 200

    assert (await shared.notice(noam, ruth)).status_code == 204
    assert (await shared.notice(dana, ruth)).status_code == 204
    assert (await shared.take_back(noam, ruth)).status_code == 204
    assert [n["given_by"] for n in (await shared.team.summary(dana))["notices"]] == [dana.account]


async def test_the_activity_log_says_which_access_ends(shared, dana, ruth):
    for stays in (True, True, False):
        assert (await shared.notice(dana, ruth, stays_as_reader=stays)).status_code == 204
    async with async_session() as session:
        rows = await session.scalars(
            select(AuditEntry).where(AuditEntry.action == "shared_vault_access_ends").order_by(AuditEntry.id)
        )
        written = [(row.old_value, row.new_value) for row in rows if shared.id in row.new_value]
    assert written == [
        (f"{ruth.email}: editor", f"{shared.id}: {ruth.email}: reader"),
        (f"{ruth.email}: reader", f"{shared.id}: {ruth.email}: none"),
    ]


async def test_a_notice_has_no_effect_on_someone_who_became_an_owner(shared, dana, noam):
    assert (await shared.notice(dana, noam)).status_code == 204
    await shared.team.change(dana, about("add_owner", noam))
    assert (await shared.team.summary(dana))["notices"] == []
    assert (await shared.push(noam, shared.record(noam))).status_code == 200


async def test_leaving_takes_effect_at_once_and_the_others_do_the_rest(shared, dana, noam, ruth):
    team = shared.team
    assert refusal(await dana.post(f"{team.path}/leave")) == (409, "team_owner_cannot_leave")
    assert (await ruth.post(f"{team.path}/leave")).status_code == 204
    assert (await ruth.overview())["teams"] == []
    not_found = (404, "team_not_found")
    assert refusal(await ruth.get(team.path)) == refusal(await ruth.post(f"{team.path}/leave")) == not_found
    assert refusal(await shared.pull(ruth)) == (404, "shared_vault_not_found")
    assert refusal(await shared.push(ruth, shared.record(ruth))) == (404, "shared_vault_not_found")
    assert (await team.people(dana))[ruth.account] == (ruth.email, "left")
    invited = await dana.post(f"{team.path}/invitations", email=ruth.email)
    assert refusal(invited) == (409, "team_member_exists")

    assert (await shared.replace_key(dana, {dana: "manager", noam: "manager"}, [], revision=0)).status_code == 204
    await team.change(dana, about("remove_member", ruth))
    await team.join(dana, ruth)
    assert (await team.people(ruth))[ruth.account] == (ruth.email, "active")


async def test_a_summary_that_waited_for_the_removal_shows_the_removal(shared, dana, noam, ruth):
    async with async_session() as session:
        await teams.locked_team(session, shared.team.id, to_change=True)
        reading = [asyncio.create_task(one.overview()) for one in (noam, ruth)]
        await asyncio.wait(reading, timeout=0.3)
        (await session.get(TeamMember, (shared.team.id, noam.account))).removed_by_event = 3
        (await session.get(TeamMember, (shared.team.id, ruth.account))).left_at = clock.now()
        await session.commit()
    of_noam, of_ruth = await asyncio.gather(*reading)
    [summary] = of_noam["teams"]
    assert (summary["number"], summary["people"], of_ruth["teams"]) == (3, [], [])


async def test_a_team_id_of_another_team_does_not_reach_a_vault(shared, dana, noam, ruth):
    other = await OnServer.created(dana)
    elsewhere = SharedVault(other, shared.id)
    assert refusal(await elsewhere.notice(dana, ruth)) == (404, "shared_vault_not_found")
    assert refusal(await elsewhere.replace_key(dana, {dana: "manager"}, [], revision=0))[0] in (404, 409, 422)
    assert (await shared.pull(ruth)).json()["generation"] == 1
