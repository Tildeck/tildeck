import base64
import hashlib
import json
import sys
from pathlib import Path

from nacl.bindings import (
    crypto_aead_xchacha20poly1305_ietf_encrypt,
    crypto_box,
    crypto_box_seed_keypair,
)
from nacl.signing import SigningKey

FILE = Path(__file__).with_name("team_log_examples.json")
HEBREW_TEAM_NAME = json.loads((Path(__file__).parents[1] / "app/locales/he.json").read_text("utf-8"))["verify_subject"]
LONGEST_NAME = "\u20ac" * 66 + ".."
VAULT = "0b7a1c52-6a0e-4a53-9f0e-3f6f6a0f5d01"
OTHER_VAULT = "c4d1f0aa-2f0b-4b38-8d6c-6a1f3a7e9b02"


def b64(value: bytes) -> str:
    return base64.b64encode(value).decode()


def digest(value: bytes) -> bytes:
    return hashlib.blake2b(value, digest_size=32).digest()


def canonical(value: object) -> bytes:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()


class Person:
    def __init__(self, name: str, account: str):
        self.name, self.account = name, account
        self.vault_key_label = f"example vault key of {name}"
        self.signing = SigningKey(self._seed(1))
        self.signing_key = bytes(self.signing.verify_key)
        self.receiving_key = crypto_box_seed_keypair(self._seed(2))[0]

    def _seed(self, number: int) -> bytes:
        return hashlib.blake2b(
            b"",
            digest_size=32,
            key=digest(self.vault_key_label.encode()),
            salt=number.to_bytes(8, "little") + bytes(8),
            person=b"tdteam01" + bytes(8),
        ).digest()

    @property
    def keys(self) -> dict:
        return {"signing_key": b64(self.signing_key), "receiving_key": b64(self.receiving_key)}

    @property
    def security_number(self) -> str:
        text = f"tildeck:member-keys:v1|{self.account}|{b64(self.signing_key)}|{b64(self.receiving_key)}"
        hashed = hashlib.blake2b(text.encode(), digest_size=40).digest()
        return " ".join(f"{int.from_bytes(hashed[i : i + 5]) % 100000:05}" for i in range(0, 40, 5))

    def example(self) -> dict:
        return {
            "name": self.name,
            "account": self.account,
            "vault_key_label": self.vault_key_label,
            **self.keys,
            "security_number": self.security_number,
        }


DANA = Person("dana", "1f0c2f56-7a55-4d0b-8f35-0a4f5d0c1a11")
NOAM = Person("noam", "2a9e3b77-10c4-4e8e-9d21-5b7c8e6f2b22")
RUTH = Person("ruth", "3c8d4a98-33d5-4f9a-a432-6c9d0f7a3c33")
PEOPLE = [DANA, NOAM, RUTH]


def check(label: str) -> str:
    return b64(digest(f"example check value {label}".encode()))


def add(person: Person, **other) -> dict:
    return {"type": "add_member", "account": person.account, **person.keys, **other}


def about(change: str, person: Person) -> dict:
    return {"type": change, "account": person.account}


def vault(change: str, access: dict[Person, str], generation: int = 1, key: str = "one", id: str = VAULT) -> dict:
    return {
        "type": change,
        "vault": id,
        "generation": generation,
        "check": check(key),
        "access": {person.account: role for person, role in access.items()},
    }


def create(access: dict[Person, str], **other) -> dict:
    return vault("create_vault", access, **other)


def set_vault(access: dict[Person, str], **other) -> dict:
    return vault("set_vault", access, **other)


class Log:
    def __init__(self, events: list[tuple[bytes, bytes]] | None = None):
        self.events = events or []

    @staticmethod
    def created(name: str = "Operations", by: Person = DANA) -> Log:
        return Log().signed(
            by,
            {
                "format": 1,
                "number": 1,
                "random": b64(digest(b"example random value")),
                "account": by.account,
                "change": {"type": "create_team", "name": name, **by.keys},
            },
        )

    @property
    def id(self) -> str:
        return b64(digest(self.events[0][0]))

    def document(self, by: Person, change: dict, **other) -> dict:
        return {
            "format": 1,
            "number": len(self.events) + 1,
            "team": self.id,
            "previous": b64(digest(self.events[-1][0])),
            "account": by.account,
            "change": change,
            **other,
        }

    def then(self, by: Person, change: dict, **other) -> Log:
        return self.signed(by, self.document(by, change, **other))

    def signed(self, by: Person, document: dict) -> Log:
        return self.raw(by, canonical(document))

    def raw(self, by: Person, event: bytes, context: bytes = b"tildeck:team-event:v1|") -> Log:
        return Log([*self.events, (event, by.signing.sign(context + event).signature)])

    def example(self) -> list[dict]:
        return [{"event": b64(event), "signature": b64(signature)} for event, signature in self.events]


def accepted() -> dict[str, Log]:
    team = Log.created()
    pair = team.then(DANA, add(NOAM))
    shared = pair.then(DANA, create({DANA: "manager", NOAM: "editor"}))
    managed = pair.then(DANA, create({DANA: "manager", NOAM: "manager"}))
    three = managed.then(NOAM, add(RUTH))
    two_owners = managed.then(DANA, about("add_owner", NOAM))
    noam_off = shared.then(DANA, set_vault({DANA: "manager"}, generation=2, key="two"))
    return {
        "a new team": team,
        "a name in Hebrew": Log.created(HEBREW_TEAM_NAME),
        "a name with every kind of escape": Log.created('\\"/\b\f\n\r\t\x00\x1f\x7f\u2028 \U0001f511'),
        "a name that starts with an invisible character": Log.created("\ufeffOperations"),
        "the longest name": Log.created(LONGEST_NAME),
        "renamed": team.then(DANA, {"type": "rename_team", "name": HEBREW_TEAM_NAME}),
        "a member": pair,
        "a shared vault": shared,
        "a second shared vault": shared.then(DANA, create({DANA: "manager"}, id=OTHER_VAULT, key="other")),
        "a manager adds a member": three,
        "a manager gives access": three.then(NOAM, set_vault({DANA: "manager", NOAM: "manager", RUTH: "reader"})),
        "an editor becomes a manager": shared.then(DANA, set_vault({DANA: "manager", NOAM: "manager"})),
        "a manager becomes an editor": managed.then(DANA, set_vault({DANA: "manager", NOAM: "editor"})),
        "an editor becomes a reader with a new key": shared.then(
            DANA, set_vault({DANA: "manager", NOAM: "reader"}, generation=2, key="two")
        ),
        "a new key for the same people": shared.then(
            DANA, set_vault({DANA: "manager", NOAM: "editor"}, generation=2, key="two")
        ),
        "a member loses the vault": noam_off,
        "a member is removed": noam_off.then(DANA, about("remove_member", NOAM)),
        "a former member is back": noam_off.then(DANA, about("remove_member", NOAM)).then(DANA, add(NOAM)),
        "two owners": two_owners,
        "the first owner steps down and stays a manager": two_owners.then(NOAM, about("remove_owner", DANA)),
        "a deleted vault": shared.then(DANA, {"type": "delete_vault", "vault": VAULT}),
        "a deleted team": shared.then(DANA, {"type": "delete_team"}),
    }


def refused() -> dict[str, Log]:
    team = Log.created()
    pair = team.then(DANA, add(NOAM))
    shared = pair.then(DANA, create({DANA: "manager", NOAM: "editor"}))
    managed = pair.then(DANA, create({DANA: "manager", NOAM: "manager"}))
    three = managed.then(NOAM, add(RUTH))
    two_owners = managed.then(DANA, about("add_owner", NOAM))
    gone = pair.then(DANA, about("remove_member", NOAM))
    deleted = team.then(DANA, {"type": "delete_team"})
    rename = {"type": "rename_team", "name": "Other"}
    document = team.document(DANA, rename)
    text = canonical(document)
    both = {DANA: "manager", NOAM: "editor"}

    def written(old: bytes, new: bytes) -> Log:
        assert text.count(old) == 1
        return team.raw(DANA, text.replace(old, new))

    first = json.loads(team.events[0][0])
    return {
        "signed by someone else": team.signed(NOAM, document),
        "signed for another purpose": team.raw(DANA, text, context=b"tildeck:shared-record-signature:v1|"),
        "a name that is too long": Log.created(LONGEST_NAME + "."),
        "a new name that is too long": team.then(DANA, {**rename, "name": LONGEST_NAME + "."}),
        "a signature that is too short": Log([*team.events, (text, team.raw(DANA, text).events[-1][1][:-1])]),
        "changed after signing": Log(
            [*team.events, (text.replace(b"Other", b"Osher"), team.raw(DANA, text).events[-1][1])]
        ),
        "an author who is not a member": team.then(RUTH, rename),
        "an author who was removed": gone.then(NOAM, rename),
        "a skipped number": team.then(DANA, rename, number=3),
        "a repeated number": team.then(DANA, rename, number=1),
        "another event before it": team.then(DANA, rename, previous=check("other")),
        "another team": team.then(DANA, rename, team=check("other")),
        "two first events": Log([*team.events, *team.events]),
        "a list that starts in the middle": Log(pair.events[1:]),
        "a first event signed by someone else": Log().signed(NOAM, first),
        "a first event with another number": Log().signed(DANA, {**first, "number": 2}),
        "spaces": written(b'"format":1', b'"format": 1'),
        "fields in another order": team.raw(DANA, json.dumps(document, separators=(",", ":")).encode()),
        "a repeated field": written(b'"format":1', b'"format":1,"format":1'),
        "an escape that is not needed": written(b"Other", b"\\u004fther"),
        "half of a surrogate pair": written(b"Other", b"\\ud83d"),
        "text that is not UTF-8": written(b"Other", b"\xff"),
        "a byte order mark": team.raw(DANA, b"\xef\xbb\xbf" + text),
        "a line at the end": team.raw(DANA, text + b"\n"),
        "a number with a fraction": written(b'"number":2', b'"number":2.0'),
        "a number as text": written(b'"number":2', b'"number":"2"'),
        "a number that is true": written(b'"number":2', b'"number":true'),
        "an unknown field": team.then(DANA, rename, note="hello"),
        "an unknown field in the change": team.then(DANA, {**rename, "note": "hello"}),
        "a missing field": team.then(DANA, {"type": "rename_team"}),
        "base64 with other last bits": pair.then(DANA, add(RUTH, signing_key=_other_last_bits(b64(RUTH.signing_key)))),
        "a key that is too short": pair.then(DANA, add(RUTH, signing_key=b64(RUTH.signing_key[:31]))),
        "an account in capital letters": pair.then(DANA, add(RUTH, account=RUTH.account.upper())),
        "a member twice": pair.then(DANA, add(NOAM)),
        "a former member with other keys": gone.then(DANA, add(NOAM, signing_key=b64(RUTH.signing_key))),
        "a member who manages nothing adds a member": shared.then(NOAM, add(RUTH)),
        "a manager removes a member": three.then(NOAM, about("remove_member", RUTH)),
        "a manager renames the team": managed.then(NOAM, rename),
        "a manager deletes the team": managed.then(NOAM, {"type": "delete_team"}),
        "a manager deletes the vault": managed.then(NOAM, {"type": "delete_vault", "vault": VAULT}),
        "a manager creates a vault": managed.then(NOAM, create({DANA: "manager"}, id=OTHER_VAULT)),
        "a manager makes himself an owner": managed.then(NOAM, about("add_owner", NOAM)),
        "a manager removes an owner from the vault": managed.then(
            NOAM, set_vault({NOAM: "manager"}, generation=2, key="two")
        ),
        "a manager makes an owner an editor": managed.then(NOAM, set_vault({DANA: "editor", NOAM: "manager"})),
        "a manager who leaves gives the new key": managed.then(
            NOAM, set_vault({DANA: "manager"}, generation=2, key="two")
        ),
        "a member who is not in a vault cannot be an owner": shared.then(
            DANA, create({DANA: "manager"}, id=OTHER_VAULT)
        ).then(DANA, about("add_owner", NOAM)),
        "an editor becomes an owner": shared.then(DANA, about("add_owner", NOAM)),
        "an owner twice": two_owners.then(DANA, about("add_owner", NOAM)),
        "a stranger becomes an owner": team.then(DANA, about("add_owner", RUTH)),
        "the last owner steps down": pair.then(DANA, about("remove_owner", DANA)),
        "someone who is not an owner steps down": managed.then(DANA, about("remove_owner", NOAM)),
        "an owner is removed": two_owners.then(DANA, about("remove_member", NOAM)),
        "a member in a vault is removed": shared.then(DANA, about("remove_member", NOAM)),
        "a stranger is removed": team.then(DANA, about("remove_member", RUTH)),
        "an editor sets the vault": shared.then(NOAM, set_vault({DANA: "manager", NOAM: "manager"})),
        "an unknown role": pair.then(DANA, create({DANA: "manager", NOAM: "admin"})),
        "a vault for a stranger": pair.then(DANA, create({DANA: "manager", RUTH: "editor"})),
        "a vault without an owner": pair.then(DANA, create({NOAM: "manager"})),
        "a vault for nobody": pair.then(DANA, create({})),
        "a vault that starts at generation 2": pair.then(DANA, create(both, generation=2)),
        "a vault twice": shared.then(DANA, create(both)),
        "a deleted vault again": shared.then(DANA, {"type": "delete_vault", "vault": VAULT}).then(DANA, create(both)),
        "a vault that does not exist is set": pair.then(DANA, set_vault(both)),
        "a vault that does not exist is deleted": pair.then(DANA, {"type": "delete_vault", "vault": VAULT}),
        "a new key without a new generation": shared.then(DANA, set_vault(both, key="two")),
        "a new generation without a new key": shared.then(DANA, set_vault(both, generation=2)),
        "a skipped generation": shared.then(DANA, set_vault(both, generation=3, key="two")),
        "an older generation": shared.then(DANA, set_vault(both, generation=2, key="two")).then(
            DANA, set_vault(both, generation=1)
        ),
        "someone loses the vault without a new key": shared.then(DANA, set_vault({DANA: "manager"})),
        "an editor becomes a reader without a new key": shared.then(DANA, set_vault({DANA: "manager", NOAM: "reader"})),
        "a change after the team was deleted": deleted.then(DANA, rename),
    }


def needs_update() -> dict[str, Log]:
    team = Log.created()
    return {
        "a newer format": team.then(DANA, {"type": "rename_team", "name": "Other"}, format=2),
        "a change from a newer app": team.then(DANA, {"type": "archive_team"}),
    }


def shared_records() -> list[dict]:
    return [
        shared_record("an entry", DANA, text='{"v":1,"type":"snippet","data":{}}'),
        shared_record(
            "a later version of another generation", NOAM, text=HEBREW_TEAM_NAME, generation=2, version=70000
        ),
        shared_record("a deletion", NOAM, text='{"deleted":true}', version=2, deleted=True),
    ]


def shared_record(
    name: str, author: Person, *, text: str, generation: int = 1, version: int = 1, deleted: bool = False
) -> dict:
    team, id = Log.created().id, "5d1e6f70-8a9b-4c0d-9e1f-2a3b4c5d6e7f"
    key_label = f"example shared vault key {generation}"
    key, nonce = digest(key_label.encode()), digest(f"example nonce of {name}".encode())[:24]
    bound = f"tildeck:shared-record:v1|{team}|{VAULT}|{generation}|{id}|{version}"
    ct = crypto_aead_xchacha20poly1305_ietf_encrypt(text.encode(), bound.encode(), nonce, key)
    signed = (
        f"tildeck:shared-record-signature:v1|{team}|{VAULT}|{generation}|{id}|{version}|{int(deleted)}"
        f"|{author.account}|{b64(nonce)}|{b64(digest(ct))}"
    )
    return {
        "name": name,
        "team_id": team,
        "vault_id": VAULT,
        "generation": generation,
        "key_label": key_label,
        "check": b64(
            hashlib.blake2b(f"tildeck:shared-vault-key:v1|{team}|{VAULT}".encode(), digest_size=32, key=key).digest()
        ),
        "sealed_to_noam": b64(sealed_box(key, NOAM.receiving_key)),
        "text": text,
        "record_id": id,
        "version": version,
        "deleted": deleted,
        "author": author.account,
        "nonce": b64(nonce),
        "ct": b64(ct),
        "signature": b64(author.signing.sign(signed.encode()).signature),
    }


def sealed_box(message: bytes, receiver: bytes) -> bytes:
    public, secret = crypto_box_seed_keypair(digest(b"example key of one sealed box"))
    nonce = hashlib.blake2b(public + receiver, digest_size=24).digest()
    return public + crypto_box(message, nonce, receiver, secret)


def _other_last_bits(text: str) -> str:
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    assert text[-1] == "=" and text[-2] != "="
    return text[:-2] + alphabet[alphabet.index(text[-2]) + 1] + "="


def state(team) -> dict:
    return {
        "id": b64(team.id),
        "number": team.number,
        "name": b64(team.name.encode()),
        "members": sorted(team.members),
        "owners": sorted(team.owners),
        "vaults": {
            id: {"generation": one.generation, "check": b64(one.check), "access": dict(sorted(one.access.items()))}
            for id, one in sorted(team.vaults.items())
        },
        "deleted": team.deleted,
    }


def replay(log: Log):
    from app import team_log

    [first, *later] = log.events
    team = team_log.start(*first)
    for event in later:
        team = team_log.follow(team, *event)
    return team


def examples() -> str:
    return (
        json.dumps(
            {
                "people": [person.example() for person in PEOPLE],
                "accepted": [
                    {"name": name, "events": log.example(), "team": state(replay(log))}
                    for name, log in accepted().items()
                ],
                "refused": [{"name": name, "events": log.example()} for name, log in refused().items()],
                "needs_update": [{"name": name, "events": log.example()} for name, log in needs_update().items()],
                "shared_records": shared_records(),
            },
            indent=1,
        )
        + "\n"
    )


if __name__ == "__main__":
    sys.stdout.write(examples())
