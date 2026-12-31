import pytest

from tests.test_account_races import answer, device_column, signin
from tests.test_accounts import Keys, approve, bearer, clean, device, link_from, mail, register, verify  # noqa: F401


def other_than(code: str) -> str:
    return f"{(int(code) + 1) % 1_000_000:06d}"


async def waiting(client, keys: Keys, target: dict) -> str:  # noqa: F811
    asked = await signin(client, keys, target)()
    assert asked.status_code == 202, answer(asked)
    code = asked.json()["approval_code"]
    assert len(code) == 6 and code.isdecimal()
    return code


def approval_link(mail) -> str:  # noqa: F811
    return link_from(next(m for m in reversed(mail.sent) if "new device" in m.subject), "approve")


async def test_a_wrong_code_approves_nothing_and_the_right_one_still_works(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    first = await register(client, keys)
    phone = device("Phone")
    code = await waiting(client, keys, phone)

    for wrong in (other_than(code), "", "\u0661\u0662\u0663\u0664\u0665\u0666"):
        assert answer(await approve(client, phone, wrong, first)) == (403, "wrong_approval_code")
    without = await client.post(f"/api/devices/{phone['id']}/approve", headers=bearer(first))
    assert answer(without) == (422, "invalid_request")
    assert await device_column(phone["id"], "status") == "pending"

    assert (await approve(client, phone, f"{code[:3]} {code[3:]}", first)).status_code == 204


@pytest.mark.parametrize("by_link", [False, True])
async def test_the_code_of_one_sign_in_does_not_approve_a_later_one_with_the_same_id(client, mail, by_link):  # noqa: F811
    keys = Keys("user@example.test")
    first = await register(client, keys)
    await verify(client, mail, keys)
    phone = device("Phone")
    owners = await waiting(client, keys, phone)
    link = approval_link(mail)
    strangers = owners
    while strangers == owners:
        strangers = await waiting(client, keys, phone)

    if by_link:
        assert (await client.post(link, data={"code": owners})).status_code == 403
    else:
        assert answer(await approve(client, phone, owners, first)) == (403, "wrong_approval_code")
    assert await device_column(phone["id"], "status") == "pending"


async def test_a_wrong_code_does_not_use_up_the_emailed_link(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    await register(client, keys)
    await verify(client, mail, keys)
    phone = device("Phone")
    code = await waiting(client, keys, phone)
    link = approval_link(mail)
    message = next(m for m in reversed(mail.sent) if "new device" in m.subject)
    page = await client.get(link)
    assert code not in message.body + page.text

    for typed in ({"code": other_than(code)}, {}):
        refused = await client.post(link, data=typed)
        assert refused.status_code == 403 and 'name="code"' in refused.text and 'role="alert"' in refused.text
        assert "Phone" in refused.text and code not in refused.text
    assert await device_column(phone["id"], "status") == "pending"

    assert (await client.post(link, data={"code": code})).status_code == 200
    assert await device_column(phone["id"], "status") == "active"


async def test_the_code_is_never_shown_where_the_approval_is_given(client, mail):  # noqa: F811
    keys = Keys("user@example.test")
    first = await register(client, keys)
    code = await waiting(client, keys, device("Phone"))
    account = await client.get("/api/account", headers=bearer(first))
    assert account.json()["approval_code_required"] is True
    assert "approval_code" not in account.json()["devices"][1] and f'"{code}"' not in account.text
