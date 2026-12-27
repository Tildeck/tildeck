import base64
import json
from collections.abc import Mapping
from dataclasses import dataclass, field, replace
from typing import Annotated, Literal

from nacl.encoding import RawEncoder
from nacl.exceptions import CryptoError
from nacl.hash import blake2b
from nacl.signing import VerifyKey
from pydantic import AfterValidator, BaseModel, ConfigDict, Field, PlainSerializer, PlainValidator, TypeAdapter

SIGNATURE_CONTEXT = b"tildeck:team-event:v1|"
LARGEST_NUMBER = 2**53 - 1
ID_PATTERN = r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
LONGEST_NAME_IN_BYTES = 200
MOST_MEMBERS = 100
MOST_VAULTS = 50


class EventRefused(Exception):
    pass


def text_of(value: bytes) -> str:
    return base64.b64encode(value).decode()


def thirty_two_bytes(value: object) -> bytes:
    if not isinstance(value, str):
        raise ValueError("must be text")
    decoded = base64.b64decode(value, validate=True)
    if len(decoded) != 32:
        raise ValueError("must be 32 bytes")
    if text_of(decoded) != value:
        raise ValueError("must be base64 in its one form")
    return decoded


def _short_enough(name: str) -> str:
    if len(name.encode()) > LONGEST_NAME_IN_BYTES:
        raise ValueError("too long")
    return name


type Name = Annotated[str, AfterValidator(_short_enough)]
type Bytes32 = Annotated[bytes, PlainValidator(thirty_two_bytes), PlainSerializer(text_of)]
type Id = Annotated[str, Field(pattern=ID_PATTERN)]
type Count = Annotated[int, Field(ge=1, le=LARGEST_NUMBER)]
type Role = Literal["reader", "editor", "manager"]


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)


class CreateTeam(_Strict):
    type: Literal["create_team"]
    name: Name
    signing_key: Bytes32
    receiving_key: Bytes32


class RenameTeam(_Strict):
    type: Literal["rename_team"]
    name: Name


class DeleteTeam(_Strict):
    type: Literal["delete_team"]


class AddMember(_Strict):
    type: Literal["add_member"]
    account: Id
    signing_key: Bytes32
    receiving_key: Bytes32


class RemoveMember(_Strict):
    type: Literal["remove_member"]
    account: Id


class AddOwner(_Strict):
    type: Literal["add_owner"]
    account: Id


class RemoveOwner(_Strict):
    type: Literal["remove_owner"]
    account: Id


class _VaultState(_Strict):
    vault: Id
    generation: Count
    check: Bytes32
    access: dict[Id, Role]


class CreateVault(_VaultState):
    type: Literal["create_vault"]


class SetVault(_VaultState):
    type: Literal["set_vault"]


class DeleteVault(_Strict):
    type: Literal["delete_vault"]
    vault: Id


type LaterChange = Annotated[
    RenameTeam | DeleteTeam | AddMember | RemoveMember | AddOwner | RemoveOwner | CreateVault | SetVault | DeleteVault,
    Field(discriminator="type"),
]


class FirstEvent(_Strict):
    format: Literal[1]
    number: Literal[1]
    random: Bytes32
    account: Id
    change: CreateTeam


class LaterEvent(_Strict):
    format: Literal[1]
    number: Count
    team: Bytes32
    previous: Bytes32
    account: Id
    change: LaterChange


type Event = FirstEvent | LaterEvent

_events: TypeAdapter[Event] = TypeAdapter(Event)


@dataclass(frozen=True)
class PublicKeys:
    signing: bytes
    receiving: bytes


@dataclass(frozen=True)
class SharedVault:
    generation: int
    check: bytes
    access: Mapping[str, Role]


@dataclass(frozen=True)
class Team:
    id: bytes
    number: int
    head: bytes
    name: str
    members: Mapping[str, PublicKeys]
    owners: frozenset[str]
    vaults: Mapping[str, SharedVault] = field(default_factory=dict)
    known_keys: Mapping[str, PublicKeys] = field(default_factory=dict)
    deleted_vaults: frozenset[str] = frozenset()
    deleted: bool = False

    def manages(self, account: str, vault: str) -> bool:
        return self.vaults[vault].access.get(account) == "manager"


def canonical(value: object) -> bytes:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()


def digest(event: bytes) -> bytes:
    return blake2b(event, digest_size=32, encoder=RawEncoder)


def decode(event: bytes) -> Event:
    try:
        decoded = _events.validate_python(json.loads(event.decode()))
        written_again = canonical(decoded.model_dump(mode="json"))
    except ValueError, RecursionError:
        raise EventRefused("not an event") from None
    if written_again != event:
        raise EventRefused("not in the one allowed form")
    return decoded


def start(event: bytes, signature: bytes) -> Team:
    first = decode(event)
    if not isinstance(first, FirstEvent):
        raise EventRefused("not the first event")
    keys = PublicKeys(first.change.signing_key, first.change.receiving_key)
    _check_signature(keys, event, signature)
    team_id = digest(event)
    return Team(
        id=team_id,
        number=1,
        head=team_id,
        name=first.change.name,
        members={first.account: keys},
        owners=frozenset({first.account}),
        known_keys={first.account: keys},
    )


def follow(team: Team, event: bytes, signature: bytes) -> Team:
    later = decode(event)
    if not isinstance(later, LaterEvent):
        raise EventRefused("a list has one first event")
    if (later.team, later.number, later.previous) != (team.id, team.number + 1, team.head):
        raise EventRefused("not the next event")
    if team.deleted:
        raise EventRefused("the team was deleted")
    if later.account not in team.members:
        raise EventRefused("the author is not a member")
    _check_signature(team.members[later.account], event, signature)
    return replace(_changed(team, later.account, later.change), number=later.number, head=digest(event))


def _check_signature(keys: PublicKeys, event: bytes, signature: bytes) -> None:
    try:
        VerifyKey(keys.signing).verify(SIGNATURE_CONTEXT + event, signature)
    except CryptoError, ValueError:
        raise EventRefused("the signature does not hold") from None


def _require(holds: bool, rule: str) -> None:
    if not holds:
        raise EventRefused(rule)


def _changed(team: Team, author: str, change: LaterChange) -> Team:
    is_owner = author in team.owners
    match change:
        case AddMember():
            manages_a_vault = any(team.manages(author, vault) for vault in team.vaults)
            _require(is_owner or manages_a_vault, "only owners and managers add members")
            return _with_member(team, change)
        case SetVault():
            _require(change.vault in team.vaults, "no such vault")
            _require(is_owner or team.manages(author, change.vault), "only owners and managers set a vault")
            return _with_vault_set(team, author, change)
    _require(is_owner, "only owners make this change")
    match change:
        case RenameTeam():
            return replace(team, name=change.name)
        case DeleteTeam():
            return replace(team, deleted=True)
        case RemoveMember():
            _require(change.account in team.members, "not a member")
            _require(change.account not in team.owners, "an owner cannot be removed")
            _require(
                all(change.account not in vault.access for vault in team.vaults.values()), "a vault names the member"
            )
            return replace(team, members={k: v for k, v in team.members.items() if k != change.account})
        case AddOwner():
            _require(change.account in team.members and change.account not in team.owners, "not a member to promote")
            _require(all(team.manages(change.account, vault) for vault in team.vaults), "not a manager of every vault")
            return replace(team, owners=team.owners | {change.account})
        case RemoveOwner():
            _require(change.account in team.owners, "not an owner")
            _require(len(team.owners) > 1, "a team always has an owner")
            return replace(team, owners=team.owners - {change.account})
        case CreateVault():
            _require(change.vault not in team.vaults.keys() | team.deleted_vaults, "the vault exists or existed")
            _require(change.generation == 1, "generations are counted from 1")
            _require(len(team.vaults) < MOST_VAULTS, "the most shared vaults a team can have")
            return _with_vault(team, change)
        case DeleteVault():
            _require(change.vault in team.vaults, "no such vault")
            return replace(
                team,
                vaults={k: v for k, v in team.vaults.items() if k != change.vault},
                deleted_vaults=team.deleted_vaults | {change.vault},
            )


def _with_member(team: Team, change: AddMember) -> Team:
    keys = PublicKeys(change.signing_key, change.receiving_key)
    _require(change.account not in team.members, "already a member")
    _require(team.known_keys.get(change.account, keys) == keys, "a former member with other keys")
    _require(len(team.members) < MOST_MEMBERS, "the most members a team can have")
    return replace(
        team,
        members={**team.members, change.account: keys},
        known_keys={**team.known_keys, change.account: keys},
    )


def _with_vault_set(team: Team, author: str, change: SetVault) -> Team:
    before = team.vaults[change.vault]
    someone_loses_access = any(
        account not in change.access or (change.access[account] == "reader" and role != "reader")
        for account, role in before.access.items()
    )
    if change.generation == before.generation:
        _require(change.check == before.check, "another key needs another generation")
        _require(not someone_loses_access, "losing access needs a new key")
    else:
        _require(change.generation == before.generation + 1, "not the next generation")
        _require(change.check != before.check, "a new generation needs a new key")
        _require(change.access.get(author) == "manager", "only a manager who stays gives a new key")
    return _with_vault(team, change)


def _with_vault(team: Team, change: CreateVault | SetVault) -> Team:
    _require(change.access.keys() <= team.members.keys(), "a vault names only members")
    _require(all(change.access.get(owner) == "manager" for owner in team.owners), "every owner is a manager")
    vault = SharedVault(change.generation, change.check, change.access)
    return replace(team, vaults={**team.vaults, change.vault: vault})
