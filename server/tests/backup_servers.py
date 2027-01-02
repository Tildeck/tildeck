import asyncio
import datetime
import ipaddress
import os
import secrets
import socket
import subprocess
from contextlib import asynccontextmanager
from dataclasses import dataclass
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

READY_SECONDS = 20


@dataclass
class Served:
    options: dict
    files: Path
    process: subprocess.Popen

    def names(self) -> list[str]:
        return sorted(path.name for path in self.files.rglob("*") if path.is_file())

    def stop(self) -> None:
        self.process.kill()
        self.process.wait()


def host_key(folder: Path) -> tuple[Path, str]:
    path = folder / f"host-{secrets.token_hex(4)}"
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", path], check=True)
    return path, " ".join(path.with_suffix(".pub").read_text().split()[:2])


def certificate(folder: Path) -> tuple[Path, Path]:
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "127.0.0.1")])
    today = datetime.datetime.now(datetime.UTC)
    made = (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(today - datetime.timedelta(days=1))
        .not_valid_after(today + datetime.timedelta(days=1))
        .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), critical=False)
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .sign(key, hashes.SHA256())
    )
    cert_path, key_path = folder / "server.crt", folder / "server.key"
    cert_path.write_bytes(made.public_bytes(serialization.Encoding.PEM))
    key_path.write_bytes(
        key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())
    )
    return cert_path, key_path


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


@asynccontextmanager
async def serving(kind: str, folder: Path):
    files = folder / kind
    files.mkdir()
    port, user, password = free_port(), f"u{secrets.token_hex(4)}", secrets.token_urlsafe(24)
    options, flags = _set_up(kind, folder, files, port, user, password)
    served_kind = {"ftps": "ftp", "sftp-key": "sftp"}.get(kind, kind)
    process = subprocess.Popen(
        ["rclone", "serve", served_kind, str(files), "--addr", f"127.0.0.1:{port}", *flags],
        env={
            "PATH": os.environ["PATH"],
            "HOME": str(folder),
            "XDG_CACHE_HOME": str(folder),
            "RCLONE_CONFIG": "",
            "RCLONE_DIR_CACHE_TIME": "0s",
        },
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    served = Served(options, files, process)
    try:
        await _answers(port)
        yield served
    finally:
        served.stop()


def _set_up(kind: str, folder: Path, files: Path, port: int, user: str, password: str) -> tuple[dict, list[str]]:
    signed_in = {"username": user, "password": password}
    flags = ["--user", user, "--pass", password]
    at = {"host": "127.0.0.1", "port": port, "folder": "deep/backups"}
    match kind:
        case "s3":
            (files / "vault").mkdir()
            return {
                "kind": "s3",
                "endpoint": f"http://127.0.0.1:{port}",
                "region": "us-east-1",
                "bucket": "vault",
                "folder": "deep/backups",
                "access_key_id": user,
                "secret_access_key": password,
            }, ["--auth-key", f"{user},{password}"]
        case "sftp":
            key, public = host_key(folder)
            return {"kind": "sftp", "host_key": public, **at, **signed_in}, [*flags, "--key", str(key)]
        case "sftp-key":
            key, public = host_key(folder)
            own = folder / "own"
            subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", password, "-f", own], check=True)
            return {
                "kind": "sftp",
                "host_key": public,
                "username": user,
                "private_key": own.read_text(),
                "passphrase": password,
                **at,
            }, ["--authorized-keys", str(own.with_suffix(".pub")), "--key", str(key)]
        case "ftp":
            return {"kind": "ftp", "encryption": "none", **at, **signed_in}, flags
        case "ftps":
            cert, key = certificate(folder)
            return {"kind": "ftp", "encryption": "implicit", **at, **signed_in}, [
                *flags,
                "--cert",
                str(cert),
                "--key",
                str(key),
            ]
        case "webdav":
            return {
                "kind": "webdav",
                "url": f"http://127.0.0.1:{port}",
                "folder": "deep/backups",
                **signed_in,
            }, flags
    raise ValueError(kind)


async def _answers(port: int) -> None:
    async with asyncio.timeout(READY_SECONDS):
        while True:
            try:
                _, writer = await asyncio.open_connection("127.0.0.1", port)
            except OSError:
                await asyncio.sleep(0.05)
            else:
                writer.close()
                return
