from pathlib import Path

from fastapi.routing import APIRoute

from app.openapi_export import render
from app.routers import account, account_changes, relay, shared_vaults, sync, teams

COMMITTED = Path(__file__).resolve().parents[1] / "openapi.json"


def test_committed_contract_matches_the_server():
    assert COMMITTED.read_text(encoding="utf-8") == render(), (
        "server/openapi.json is out of date. Regenerate it and the app's API client: "
        "scripts/verify.sh --area contract prints the exact commands."
    )


OPERATIONS = [
    r
    for router in (account, account_changes, sync, relay, teams, shared_vaults)
    for r in router.router.routes
    if isinstance(r, APIRoute)
]


def _needs_a_signed_in_device(dependant) -> bool:
    return any(d.call is account.signed_in_device or _needs_a_signed_in_device(d) for d in dependant.dependencies)


def test_every_operation_of_a_signed_in_device_documents_what_the_account_can_refuse():
    operations = [r for r in OPERATIONS if _needs_a_signed_in_device(r.dependant)]
    assert len(operations) > 10
    missing = [r.operation_id for r in operations if not {401, 403} <= r.responses.keys()]
    assert missing == []


def test_every_operation_that_finds_an_account_by_its_keys_documents_a_disabled_one():
    by_id = {r.operation_id: r for r in OPERATIONS}
    for operation in ("signin", "restoreAccount", "claimDevice", "startRecovery", "completeRecovery"):
        assert 403 in by_id[operation].responses, operation
