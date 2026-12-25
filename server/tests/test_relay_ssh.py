import asyncio
import hashlib
import os
import secrets
import signal
import socket
import sys
from contextlib import asynccontextmanager
from pathlib import Path

import pytest

from app import relay
from app.relay import hub
from tests.test_accounts import clean, mail  # noqa: F401
from tests.test_relay import SECONDS, add_agent, fresh_limits, serving, until  # noqa: F401
from tests.test_sync import signed_up

HERE = Path(__file__).parent
SSHD = "/usr/sbin/sshd"


async def run(*command, **options):
    process = await asyncio.create_subprocess_exec(
        *command, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, **options
    )
    async with asyncio.timeout(SECONDS):
        out, err = await process.communicate()
    return process.returncode, out, err.decode()


@asynccontextmanager
async def process(*command, **options):
    started = await asyncio.create_subprocess_exec(*command, **options)
    try:
        yield started
    finally:
        if started.returncode is None:
            started.terminate()
        async with asyncio.timeout(SECONDS):
            await started.wait()


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def answers(port):
    with socket.socket() as probe:
        return probe.connect_ex(("127.0.0.1", port)) == 0


@pytest.fixture
async def machine(tmp_path):
    for key in ("host", "user"):
        code, _, err = await run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", tmp_path / key)
        assert code == 0, err
    port = free_port()
    (tmp_path / "sshd_config").write_text(
        f"ListenAddress 127.0.0.1:{port}\n"
        f"HostKey {tmp_path}/host\n"
        f"AuthorizedKeysFile {tmp_path}/user.pub\n"
        "PidFile none\nStrictModes no\nUsePAM no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n"
    )
    (tmp_path / "known_hosts").write_text("office-server " + (tmp_path / "host.pub").read_text())
    async with process(SSHD, "-D", "-e", "-f", tmp_path / "sshd_config", stderr=asyncio.subprocess.DEVNULL):
        await until(lambda: answers(port))
        yield port


@asynccontextmanager
async def agent_process(server, agent, *ports):
    environment = {
        "PATH": os.environ["PATH"],
        "TILDECK_SERVER": f"http://{server}",
        "TILDECK_AGENT_TOKEN": agent[1],
        "TILDECK_ALLOW": ",".join(f"127.0.0.1:{port}" for port in ports),
    }
    async with process(sys.executable, HERE / "tildeck_agent.py", env=environment) as running:
        await until(lambda: hub.is_online(agent[0]))
        yield running


def ssh(tmp_path, server, auth, agent_id, port, *remote, **options):
    proxy = f"{sys.executable} {HERE / 'relay_proxy_command.py'} {server} {agent_id} 127.0.0.1 {port}"
    settings = {
        "ProxyCommand": proxy,
        "IdentityFile": tmp_path / "user",
        "UserKnownHostsFile": tmp_path / "known_hosts",
        "StrictHostKeyChecking": "yes",
        "BatchMode": "yes",
    }
    flags = [part for name, value in settings.items() for part in ("-o", f"{name}={value}")]
    token = auth["Authorization"].removeprefix("Bearer ")
    environment = {"PATH": os.environ["PATH"], "DEVICE_TOKEN": token}
    return run("ssh", "-F", "none", *flags, "app@office-server", *remote, env=environment, **options)


async def test_ssh_works_through_a_real_server_and_agent(client, mail, machine, tmp_path):  # noqa: F811
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    unlisted = free_port()
    async with serving(lifespan="on") as server, agent_process(server, agent, machine) as running:
        code, out, err = await ssh(tmp_path, server, auth, agent[0], machine, "echo $((6 * 7))")
        assert (code, out) == (0, b"42\n"), err

        (tmp_path / "upload").write_bytes(content := secrets.token_bytes(8 * 1024 * 1024))
        with (tmp_path / "upload").open("rb") as upload:
            code, out, err = await ssh(tmp_path, server, auth, agent[0], machine, "sha256sum", stdin=upload)
        assert out.split()[0].decode() == hashlib.sha256(content).hexdigest(), err

        code, out, _ = await ssh(tmp_path, server, auth, agent[0], machine, f"cat {tmp_path}/upload")
        assert (code, out) == (0, content)

        code, _, err = await ssh(tmp_path, server, auth, agent[0], unlisted, "true")
        assert code == 255 and "relay: relay_address_not_allowed" in err

        stranger = await signed_up(client, mail, "stranger@example.test")
        code, _, err = await ssh(tmp_path, server, stranger, agent[0], machine, "true")
        assert code == 255 and "relay: relay_agent_not_found" in err

        running.send_signal(signal.SIGTERM)
        async with asyncio.timeout(5):
            assert await running.wait() == 0
        await until(lambda: not hub.is_online(agent[0]))
        code, _, err = await ssh(tmp_path, server, auth, agent[0], machine, "true")
        assert code == 255 and "relay: relay_agent_offline" in err


async def test_the_running_server_ends_the_session_of_a_revoked_device_by_itself(
    client,
    mail,  # noqa: F811
    machine,
    tmp_path,
    monkeypatch,
):
    monkeypatch.setattr(relay, "RECHECK_SECONDS", 0.5)
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    async with serving(lifespan="on") as server, agent_process(server, agent, machine):
        reached = tmp_path / "reached"
        session = asyncio.create_task(
            ssh(tmp_path, server, auth, agent[0], machine, f"touch {reached}; exec sleep 600")
        )
        await until(reached.exists)
        await asyncio.sleep(1.5)
        assert not session.done(), "an allowed device keeps its session"

        [device] = (await client.get("/api/account", headers=auth)).json()["devices"]
        assert (await client.post(f"/api/devices/{device['id']}/revoke", headers=auth)).status_code == 204
        async with asyncio.timeout(5):
            code, _, err = await session
        assert code == 255 and "relay: unauthorized" in err
        assert hub.is_online(agent[0]), "the agent belongs to the account and stays"


async def test_the_agent_returns_after_a_server_restart(client, mail, machine, tmp_path):  # noqa: F811
    auth = await signed_up(client, mail)
    agent = await add_agent(client, auth)
    port = free_port()
    before, after = asyncio.Event(), asyncio.Event()

    async def first_server():
        async with serving(port=port):
            await before.wait()
        after.set()

    first = asyncio.create_task(first_server())
    await until(lambda: answers(port))
    async with agent_process(f"127.0.0.1:{port}", agent, machine):
        before.set()
        await after.wait()
        await first
        assert not hub.is_online(agent[0])
        async with serving(port=port) as server:
            await until(lambda: hub.is_online(agent[0]))
            code, _, err = await ssh(tmp_path, server, auth, agent[0], machine, "true")
            assert code == 0, err
