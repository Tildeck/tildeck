"""Whether a newer Tildeck release exists. Asked of GitHub, by this server,
only while the operator has turned the check on."""

import asyncio
import json
import logging
import re
import time
import urllib.error
import urllib.request
from typing import Literal

from pydantic import BaseModel
from starlette.concurrency import run_in_threadpool

from app.config import get_app_version

logger = logging.getLogger("tildeck.releases")

LATEST_RELEASE = "https://api.github.com/repos/Tildeck/tildeck/releases/latest"
KEEP_ANSWER_SECONDS = 6 * 3600
KEEP_FAILURE_SECONDS = 10 * 60
MAX_ANSWER_BYTES = 1024 * 1024
_VERSION = re.compile(r"v?(\d+)\.(\d+)\.(\d+)")


class ReleaseState(BaseModel):
    state: Literal["off", "current", "newer", "unknown"]
    latest: str | None = None


def _parts(version: str) -> tuple[int, ...] | None:
    match = _VERSION.fullmatch(version.strip())
    return tuple(int(part) for part in match.groups()) if match else None


def _fetch() -> str | None:
    request = urllib.request.Request(
        LATEST_RELEASE, headers={"Accept": "application/vnd.github+json", "User-Agent": "tildeck-server"}
    )
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return json.loads(response.read(MAX_ANSWER_BYTES))["tag_name"]
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


class ReleaseCheck:
    def __init__(self) -> None:
        self._lock = asyncio.Lock()
        self.forget()

    def forget(self) -> None:
        self._state = ReleaseState(state="unknown")
        self._expires = 0.0

    async def state(self) -> ReleaseState:
        async with self._lock:
            if time.monotonic() >= self._expires:
                self._state, keep = await self._ask()
                self._expires = time.monotonic() + keep
            return self._state

    async def _ask(self) -> tuple[ReleaseState, float]:
        try:
            tag = await run_in_threadpool(_fetch)
            if tag is None:
                return ReleaseState(state="current"), KEEP_ANSWER_SECONDS
            latest, running = _parts(tag), _parts(get_app_version())
            if latest is None or running is None:
                raise ValueError("unexpected version")
        except Exception as error:  # noqa: BLE001 - without an answer the panel says so
            logger.warning("Could not ask GitHub for the latest release: %s", error)
            return ReleaseState(state="unknown"), KEEP_FAILURE_SECONDS
        name = ".".join(str(part) for part in latest)
        return ReleaseState(state="newer" if latest > running else "current", latest=name), KEEP_ANSWER_SECONDS


releases = ReleaseCheck()
