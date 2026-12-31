"""The email address check: the rule of the regular expression it replaced,
without its backtracking."""

import re
import time

import pytest

from app import settings_store
from app.accounts import is_email

# The expression is_email replaced, kept here to compare against.
OLD = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")

SAMPLES = [
    "ops@example.com",
    "a.b+c@sub.example.co.il",
    "a@b.c",
    "a@b..c",
    "a@.b",
    "a@b.",
    "@b.c",
    "a@b",
    "a@@b.c",
    "a@b@c.d",
    "a b@c.d",
    "a@b.c ",
    "a@b\t.c",
    "",
    "@",
    "a@",
    ".@a.b",
    "user@xn--exmple-cua.com",
]


@pytest.mark.parametrize("value", SAMPLES)
def test_same_answer_as_the_old_expression(value):
    assert is_email(value) is bool(OLD.match(value))


def test_crafted_input_is_answered_at_once():
    crafted = "a@" + "." * 318
    start = time.perf_counter()
    assert is_email(crafted) is False
    assert time.perf_counter() - start < 0.01


@pytest.mark.parametrize(
    "value",
    [
        '"https://example.com"<mallory@evil.example>',
        "alice@example.com<mallory@evil.example>",
        "alice,bob@example.com",
        "alice;bob@example.com",
        "alice@example.com,bob",
        "alice\u202e@example.com",
        "alice\x00@example.com",
        "alice\uff20evil.example@example.com",
        "(comment)alice@example.com",
        "=?utf-8?q?mallory=40evil.example=3E?=@example.com",
    ],
)
def test_only_a_plain_address_is_an_address(value):
    assert is_email(value) is False


@pytest.mark.parametrize(
    "value", ["o'brien@example.com", "a.b+tag@sub.example.co.il", "\u05d3\u05e0\u05d4@example.com"]
)
def test_real_addresses_stay_addresses(value):
    assert is_email(value) is True


def test_the_sender_may_still_have_a_display_name():
    settings_store._validate_sender("smtp_from", "Tildeck<no-reply@example.com>")
    with pytest.raises(settings_store.InvalidSettingValue):
        settings_store._validate_sender("smtp_from", "Tildeck<no-reply>")
