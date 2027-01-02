import asyncio
import base64
import hashlib
import os
from collections.abc import AsyncIterable, AsyncIterator
from contextlib import AbstractAsyncContextManager, asynccontextmanager, suppress
from typing import Literal

from pydantic import BaseModel, Field, field_validator, model_validator

from app.protocol import ErrorCode

Kind = Literal["s3", "sftp", "ftp", "webdav"]

STOP_SECONDS = 5
KEYSCAN_SECONDS = 10
UNKNOWN_SIZE = -1
NO_FOLDER_EXIT_CODE = 3
CHUNK_BYTES = 256 * 1024
FLAGS = ("--retries", "1", "--low-level-retries", "3", "--contimeout", "15s", "--timeout", "60s")
HOST_KEY_TYPES = ("ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa")
HOST = r"^[A-Za-z0-9._:%][A-Za-z0-9._:%-]{0,252}$"
URL = r"^https?://[^\s/?#@]+(/[^\s?#]*)?$"

_SIGNS = (
    (ErrorCode.backup_host_key_changed, ("host key mismatch",)),
    (
        ErrorCode.backup_sign_in_refused,
        (
            "unable to authenticate",
            "ssh: no key found",
            "failed to parse private key",
            "530 ",
            "401 unauthorized",
            "403 forbidden",
            "statuscode: 401",
            "statuscode: 403",
            "accessdenied",
            "signaturedoesnotmatch",
            "invalidaccesskeyid",
        ),
    ),
    (ErrorCode.backup_certificate_refused, ("x509:", "tls: failed to verify", "certificate")),
    (
        ErrorCode.backup_unreachable,
        ("dial tcp", "no such host", "connection refused", "connection reset", "i/o timeout", "deadline exceeded"),
    ),
)


class DestinationFailed(Exception):
    def __init__(self, code: ErrorCode) -> None:
        super().__init__(code.value)
        self.code = code


class DestinationOptions(BaseModel):
    kind: Kind
    folder: str = Field(default="", max_length=500, description="With S3, the folder inside the bucket")
    host: str | None = Field(default=None, pattern=HOST, description="SFTP and FTP")
    port: int | None = Field(default=None, ge=1, le=65535, description="SFTP and FTP")
    username: str | None = Field(default=None, max_length=300, description="SFTP, FTP, and WebDAV")
    password: str | None = Field(default=None, max_length=1000, description="SFTP, FTP, and WebDAV")
    private_key: str | None = Field(default=None, max_length=20_000, description="SFTP, in place of a password")
    passphrase: str | None = Field(default=None, max_length=1000, description="Opens the private key")
    host_key: str | None = Field(
        default=None, max_length=2000, description="SFTP: the key that the user accepted, as type and base64"
    )
    encryption: Literal["explicit", "implicit", "none"] | None = Field(default=None, description="FTP")
    url: str | None = Field(default=None, max_length=1000, pattern=URL, description="WebDAV")
    endpoint: str | None = Field(default=None, max_length=1000, pattern=URL, description="S3; absent for Amazon")
    region: str | None = Field(default=None, max_length=100, description="S3")
    bucket: str | None = Field(default=None, max_length=255, pattern=r"^[A-Za-z0-9._-]+$", description="S3")
    access_key_id: str | None = Field(default=None, max_length=300, description="S3")
    secret_access_key: str | None = Field(default=None, max_length=1000, description="S3")

    @field_validator("*")
    @classmethod
    def _one_line(cls, value: object, info) -> object:
        if isinstance(value, str) and info.field_name != "private_key" and not value.isprintable():
            raise ValueError("must be one line of printable text")
        return value or None if info.field_name not in ("kind", "folder") else value

    @model_validator(mode="after")
    def _complete(self) -> "DestinationOptions":
        needed = {
            "s3": ("bucket", "access_key_id", "secret_access_key"),
            "sftp": ("host", "port", "username", "host_key"),
            "ftp": ("host", "port", "username", "password", "encryption"),
            "webdav": ("url",),
        }[self.kind]
        if any(getattr(self, name) is None for name in needed):
            raise ValueError(f"{self.kind} needs {', '.join(needed)}")
        if self.kind == "sftp":
            if (self.password is None) == (self.private_key is None):
                raise ValueError("sftp needs a password or a private key")
            if self.host_key.split(" ")[0] not in HOST_KEY_TYPES or len(self.host_key.split(" ")) != 2:
                raise ValueError("not a host key")
        return self

    @property
    def place(self) -> str:
        match self.kind:
            case "s3":
                return "/".join(part for part in (self.bucket, self.folder.strip("/")) if part)
            case "webdav":
                return "/".join(part for part in (self.url.rstrip("/"), self.folder.strip("/")) if part)
            case _:
                return f"{self.host}:{self.folder}" if self.folder else self.host

    @property
    def _remote_folder(self) -> str:
        folder = self.folder if self.kind == "sftp" else self.folder.strip("/")
        return "/".join(part for part in (self.bucket, folder) if part) if self.kind == "s3" else folder

    def remote(self, name: str = "") -> str:
        folder = self._remote_folder
        return f"dest:{folder.rstrip('/')}/{name}" if folder else f"dest:{name}"


async def _environment(options: DestinationOptions) -> dict[str, str]:
    match options.kind:
        case "s3":
            settings = {
                "provider": "Other" if options.endpoint else "AWS",
                "endpoint": options.endpoint,
                "region": options.region,
                "access_key_id": options.access_key_id,
                "secret_access_key": options.secret_access_key,
                "no_check_bucket": "true",
            }
        case "sftp":
            settings = {
                "host": options.host,
                "port": str(options.port),
                "user": options.username,
                "pass": await _obscured(options.password),
                "key_pem": options.private_key and options.private_key.strip().replace("\r", "").replace("\n", "\\n"),
                "key_file_pass": await _obscured(options.passphrase),
                "host_keys": options.host_key,
                "shell_type": "none",
            }
        case "ftp":
            settings = {
                "host": options.host,
                "port": str(options.port),
                "user": options.username,
                "pass": await _obscured(options.password),
                "explicit_tls": str(options.encryption == "explicit").lower(),
                "tls": str(options.encryption == "implicit").lower(),
            }
        case "webdav":
            settings = {
                "url": options.url,
                "vendor": "other",
                "user": options.username,
                "pass": await _obscured(options.password),
            }
    return _own_environment() | {
        f"RCLONE_CONFIG_DEST_{name.upper()}": value
        for name, value in ({"type": options.kind} | settings).items()
        if value is not None
    }


def _own_environment() -> dict[str, str]:
    return {"PATH": os.environ["PATH"], "HOME": "/tmp", "RCLONE_CONFIG": ""}


async def _obscured(secret: str | None) -> str | None:
    if secret is None:
        return None
    async with _running(("rclone", "obscure", "-"), _own_environment()) as process:
        output, _ = await process.communicate(secret.encode())
    return output.decode().strip()


@asynccontextmanager
async def _running(command: tuple[str, ...], environment: dict[str, str]) -> AsyncIterator[asyncio.subprocess.Process]:
    process = await asyncio.create_subprocess_exec(
        *command,
        env=environment,
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        yield process
    finally:
        if process.returncode is None:
            await asyncio.shield(_stop(process))


async def _stop(process: asyncio.subprocess.Process) -> None:
    with suppress(ProcessLookupError):
        process.terminate()
    try:
        async with asyncio.timeout(STOP_SECONDS):
            await process.wait()
    except TimeoutError:
        with suppress(ProcessLookupError):
            process.kill()
        await process.wait()


def _failure(errors: bytes, otherwise: ErrorCode = ErrorCode.backup_failed) -> DestinationFailed:
    text = errors.decode(errors="replace").lower()
    for code, signs in _SIGNS:
        if any(sign in text for sign in signs):
            return DestinationFailed(code)
    return DestinationFailed(otherwise)


async def _feed(process: asyncio.subprocess.Process, pieces: AsyncIterable[bytes]) -> None:
    try:
        async for piece in pieces:
            process.stdin.write(piece)
            await process.stdin.drain()
    except BrokenPipeError, ConnectionResetError:
        return
    finally:
        process.stdin.close()


async def _rclone(
    options: DestinationOptions,
    *arguments: str,
    pieces: AsyncIterable[bytes] | None = None,
    without_folder: ErrorCode = ErrorCode.backup_failed,
) -> bytes:
    async with _running(("rclone", *FLAGS, *arguments), await _environment(options)) as process:
        async with asyncio.TaskGroup() as group:
            group.create_task(_feed(process, pieces or _lines([])))
            output = group.create_task(process.stdout.read())
            errors = group.create_task(process.stderr.read())
        if code := await process.wait():
            raise _failure(errors.result(), without_folder if code == NO_FOLDER_EXIT_CODE else ErrorCode.backup_failed)
        return output.result()


@asynccontextmanager
async def _until(moment: float) -> AsyncIterator[None]:
    try:
        async with asyncio.timeout_at(moment):
            yield
    except TimeoutError:
        raise DestinationFailed(ErrorCode.backup_unreachable) from None


def _at_most(seconds: float) -> AbstractAsyncContextManager[None]:
    return _until(asyncio.get_running_loop().time() + seconds)


async def check(options: DestinationOptions, *, seconds: float) -> None:
    async with _at_most(seconds):
        await _rclone(options, "mkdir", options.remote())
        await _rclone(options, "lsf", "--files-only", options.remote())


async def upload(
    options: DestinationOptions, name: str, size: int, pieces: AsyncIterable[bytes], *, seconds: float
) -> None:
    async with _at_most(seconds):
        await _rclone(options, "rcat", "--size", str(size), options.remote(name), pieces=pieces)


async def existing(options: DestinationOptions, sizes: dict[str, int], *, seconds: float) -> set[str]:
    async with _at_most(seconds):
        listed = await _rclone(
            options,
            "lsf",
            "--format",
            "sp",
            *_exactly(options),
            pieces=_lines(list(sizes)),
            without_folder=ErrorCode.backup_file_missing,
        )
    found = {name: int(size) for size, _, name in (line.partition(";") for line in listed.decode().splitlines())}
    return {name for name, size in found.items() if size in (sizes.get(name), UNKNOWN_SIZE)}


async def delete(options: DestinationOptions, names: list[str], *, seconds: float) -> None:
    async with _at_most(seconds):
        await _rclone(options, "delete", *_exactly(options), pieces=_lines(names))


def _exactly(options: DestinationOptions) -> tuple[str, ...]:
    return ("--files-from-raw", "-", options.remote())


async def _lines(names: list[str]) -> AsyncIterator[bytes]:
    yield "\n".join(names).encode()


@asynccontextmanager
async def download(options: DestinationOptions, name: str, *, seconds: float) -> AsyncIterator[AsyncIterator[bytes]]:
    until = asyncio.get_running_loop().time() + seconds
    environment = await _environment(options)
    async with _running(("rclone", *FLAGS, "cat", options.remote(name)), environment) as process:
        process.stdin.close()
        errors = asyncio.create_task(process.stderr.read())

        async def next_piece() -> bytes:
            async with _until(until):
                piece = await process.stdout.read(CHUNK_BYTES)
                if not piece and await process.wait() != 0:
                    raise _failure(await errors)
                return piece

        async def pieces() -> AsyncIterator[bytes]:
            while piece := await next_piece():
                yield piece

        yield pieces()


async def read_host_key(host: str, port: int) -> str:
    command = ("ssh-keyscan", "-T", str(KEYSCAN_SECONDS), "-p", str(port), "-t", "ed25519,ecdsa,rsa", "--", host)
    async with _at_most(KEYSCAN_SECONDS * 2), _running(command, _own_environment()) as process:
        output, _ = await process.communicate()
    keys = {}
    for line in output.decode(errors="replace").splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[1] in HOST_KEY_TYPES:
            keys[parts[1]] = parts[2]
    for kind in HOST_KEY_TYPES:
        if kind in keys:
            return f"{kind} {keys[kind]}"
    raise DestinationFailed(ErrorCode.backup_unreachable)


def fingerprint(host_key: str) -> str:
    digest = hashlib.sha256(base64.b64decode(host_key.split(" ")[1])).digest()
    return "SHA256:" + base64.b64encode(digest).decode().rstrip("=")
