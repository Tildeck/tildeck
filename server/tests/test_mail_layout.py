import re

import pytest

from app import mailer

VALUES = {
    "server": "https://sync.example.test",
    "device": "Laptop",
    "agent": "Office",
    "place": "sftp.example.test:backups",
    "by": "inviter@example.test",
    "team": "Operations",
    "email": "person@example.test",
    "code": "hT3k9QmVx2LpA8sd",
    "expires": "2027-01-04 10:00 UTC",
    "date": "2027-01-05 10:00 UTC",
    "link": "https://sync.example.test/links/approve/abc",
}
KINDS = [key.removesuffix("_subject") for key in mailer.strings("en") if key.endswith("_subject")]


def compose(kind: str, locale: str = "en", **changed: str) -> mailer.Mail:
    template = mailer.strings(locale)[f"{kind}_body"]
    values = {key: value for key, value in (VALUES | changed).items() if key == "server" or f"{{{key}}}" in template}
    return mailer.compose(to="person@example.test", locale=locale, kind=kind, values=values)


@pytest.mark.parametrize("locale", mailer.LOCALES)
@pytest.mark.parametrize("kind", KINDS)
def test_every_message_shows_all_its_values_in_both_forms(kind, locale):
    mail = compose(kind, locale)
    template = mailer.strings(locale)[f"{kind}_body"]
    for key, value in VALUES.items():
        if f"{{{key}}}" in template:
            assert value in mail.body
            assert value.removeprefix("https://") in mail.html
    assert not re.search(r"\{\w+\}", mail.body)
    assert not re.search(r">[^<]*\{\w+\}[^<]*<", mail.html.split("</style>")[1])


@pytest.mark.parametrize("locale", mailer.LOCALES)
def test_what_an_invited_person_types_has_a_line_of_its_own_so_hebrew_does_not_reorder_it(locale):
    typed = {"server": "https://sync.example.test/", "email": "123@example.test", "code": "-1hT3"}
    assert set(typed.values()) <= set(compose("invite", locale, **typed).body.splitlines())


@pytest.mark.parametrize(("locale", "direction"), [("en", "ltr"), ("he", "rtl")])
def test_the_direction_is_on_the_page_and_on_the_outer_tables(locale, direction):
    html = compose("device_added", locale).html
    assert f'<html dir="{direction}"' in html and f'<body dir="{direction}"' in html
    assert len(re.findall(rf'<table role="presentation"[^>]*dir="{direction}"', html)) == 2


def test_a_name_someone_else_chose_cannot_add_markup():
    html = compose("team_added", team='<a href="https://evil.example">Open</a>').html
    assert "<a " not in html and "&lt;a href=" in html


def test_a_name_with_braces_is_shown_as_it_is():
    mail = compose("device_added", device="{server} {0}")
    assert "{server} {0}" in mail.body and "{server} {0}" in mail.html


@pytest.mark.parametrize("kind", ["verify", "approve", "email_confirm", "invite"])
def test_a_message_with_an_address_has_one_button_that_opens_it(kind):
    assert re.findall(r'<a href="([^"]+)"', compose(kind).html) == [VALUES["link"]]


@pytest.mark.parametrize("kind", ["device_added", "password_changed", "account_erased"])
def test_a_message_without_an_address_has_no_link(kind):
    assert "<a " not in compose(kind).html


def test_surfaces_and_lines_are_neutral_grey_so_outlook_keeps_them_apart_in_dark_mode():
    html = compose("device_added").html
    colours = re.findall(
        r"(?:background-color|border-color): ?#([0-9a-f]{6})|border-top:1px solid #([0-9a-f]{6})", html
    )
    greys = {a or b for a, b in colours} - {"2dd4bf"}
    assert greys == {"ffffff", "eeeeee", "e0e0e0", "141414", "202020", "333333"}
    assert "[data-ogsb] .email-panel { background-color: #202020 !important; }" in html


def test_links_a_mail_client_adds_take_the_text_colour_and_the_button_keeps_its_own():
    html = compose("approve").html
    assert ".email-bg a { color: inherit !important; text-decoration: none !important; }" in html
    assert ".email-bg .email-button a { color: #ffffff !important; }" in html


def test_a_long_value_goes_under_its_label():
    name = "A device with quite a long name of its own"
    assert re.search(
        rf"<div [^>]*>Device</div><div [^>]*><span [^>]*>{name}</span></div>", compose("device_added", device=name).html
    )
