import re
from html import escape
from pathlib import Path

LOGO_CID = "tildeck-logo"
LOGO_PNG = (Path(__file__).parent / "mail_logo.png").read_bytes()

DETAILS = ("by", "team", "device", "agent", "server", "email", "code", "expires", "date")
SIDE_BY_SIDE_MAX = 28

_FONT = "font-family:-apple-system,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;"
_TABLE = 'role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"'
_LINE = "border-top:1px solid #e0e0e0;"
_MUTED = "color:#616161;"
_CSS = f"""
td, a {{ {_FONT} }}
.email-bg a {{ color: inherit !important; text-decoration: none !important; }}
.email-bg .email-button a {{ color: #ffffff !important; }}
@media (prefers-color-scheme: dark) {{
  .email-page, .email-bg {{ background-color: #141414 !important; }}
  .email-panel {{ background-color: #202020 !important; }}
  .email-line {{ border-color: #333333 !important; }}
  .email-text {{ color: #f2f2f2 !important; }}
  .email-muted {{ color: #a3a3a3 !important; }}
  .email-button {{ background-color: #2dd4bf !important; }}
  .email-bg .email-button a {{ color: #0a0a0a !important; }}
}}
[data-ogsb] .email-bg {{ background-color: #ffffff !important; }}
[data-ogsb] .email-panel {{ background-color: #202020 !important; }}
[data-ogsb] .email-line {{ border-color: #333333 !important; }}
"""
_QUOTED_VALUE = re.compile(r"&quot;(\{\w+\})&quot;")


def _strong(value: str) -> str:
    return f'<b class="email-text" dir="auto" style="color:#1a1a1a;">{escape(value)}</b>'


def _sentence(template: str, values: dict[str, str]) -> str:
    text = _QUOTED_VALUE.sub(r"\1", escape(template))
    return text.format(**{key: _strong(value) for key, value in values.items()})


def _button(label: str, url: str) -> str:
    return (
        f'<table {_TABLE}><tr><td align="center" class="email-button" bgcolor="#0f766e" '
        'style="background-color:#0f766e;border-radius:10px;mso-padding-alt:13px 16px;">'
        f'<a href="{escape(url)}" style="display:block;padding:13px 16px;font-size:16px;line-height:1.4;'
        f'font-weight:700;color:#ffffff;text-decoration:none !important;">{escape(label)}</a></td></tr></table>'
    )


def _detail(label: str, value: str, *, end: str) -> str:
    shown = f'<span dir="auto">{escape(value)}</span>'
    if len(value) > SIDE_BY_SIDE_MAX:
        return (
            f'<tr><td colspan="2" class="email-line" style="{_LINE}padding:11px 16px;font-size:15px;">'
            f'<div class="email-muted" style="{_MUTED}">{escape(label)}</div>'
            f'<div style="font-weight:600;">{shown}</div></td></tr>'
        )
    return (
        f'<tr><td valign="top" class="email-line email-muted" style="{_MUTED}{_LINE}padding:11px 16px;font-size:15px;">'
        f"{escape(label)}</td>"
        f'<td valign="top" align="{end}" class="email-line" '
        f'style="{_LINE}padding:11px 16px;font-size:15px;font-weight:600;text-align:{end};">{shown}</td></tr>'
    )


def _panel(title: str, rows: list[str]) -> str:
    return (
        f'<table {_TABLE} class="email-panel" bgcolor="#eeeeee" style="background-color:#eeeeee;border-radius:12px;">'
        f'<tr><td colspan="2" style="padding:12px 16px;"><b>{escape(title)}</b></td></tr>{"".join(rows)}</table>'
    )


def _blocks(paragraph: str, values: dict[str, str], labels: dict[str, str]) -> list[str]:
    lines = paragraph.split("\n")
    blocks = [] if lines[0] == "{link}" else [_sentence(lines[0], values)]
    return blocks + ([_button(labels["action"], values["link"])] if "{link}" in lines else [])


def render(*, locale: str, heading: str, body: str, values: dict[str, str], labels: dict[str, str]) -> str:
    direction, start, end = ("rtl", "right", "left") if locale == "he" else ("ltr", "left", "right")
    lead, *rest = body.split("\n\n")
    values = {**values, "server": values["server"].removeprefix("https://")}
    details = [_detail(labels[key], values[key], end=end) for key in DETAILS if values.get(key)]
    blocks = [_panel(labels["details"], details)] if details else []
    blocks += _blocks(lead, values, labels)[1:]
    for paragraph in rest:
        blocks += _blocks(paragraph, values, labels)
    rows = "".join(f'<tr><td style="padding-top:16px;">{block}</td></tr>' for block in blocks)
    return (
        f'<!doctype html><html dir="{direction}" lang="{locale}"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta name="color-scheme" content="light dark"><meta name="supported-color-schemes" content="light dark">'
        f"<style>{_CSS}</style></head>"
        f'<body dir="{direction}" class="email-page" style="margin:0;padding:0;background-color:#ffffff;">'
        f'<table {_TABLE} class="email-bg" dir="{direction}" bgcolor="#ffffff" style="background-color:#ffffff;">'
        f'<tr><td align="center" class="email-text" style="{_FONT}color:#1a1a1a;font-size:16px;line-height:1.5;'
        'word-break:break-word;padding:20px 16px 24px;">'
        '<!--[if mso]><table role="presentation" width="560" cellpadding="0" cellspacing="0" border="0"><tr><td>'
        "<![endif]-->"
        f'<table {_TABLE} dir="{direction}" style="max-width:560px;text-align:{start};">'
        '<tr><td><table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>'
        f'<td><img src="cid:{LOGO_CID}" width="28" height="28" alt="" style="display:block;border:0;"></td>'
        '<td style="padding:0 10px;font-size:15px;font-weight:700;">Tildeck</td></tr></table></td></tr>'
        f'<tr><td style="padding-top:22px;font-size:26px;line-height:1.2;font-weight:700;">{escape(heading)}</td></tr>'
        f'<tr><td class="email-muted" style="{_MUTED}padding-top:8px;">{_blocks(lead, values, labels)[0]}</td></tr>'
        f"{rows}</table><!--[if mso]></td></tr></table><![endif]--></td></tr></table></body></html>"
    )
