# Running a relay agent

A relay agent lets your devices reach SSH servers that they cannot reach by themselves, such as the machines at home or in an office behind a router. It is one small container that you run next to those machines. It opens no port: it connects out to your Tildeck server, and your devices reach your machines through that connection.

This guide is for the person who runs the agent. The operator of the Tildeck server needs only the [HTTPS section](deployment.md#4-put-https-in-front) of the server's guide.

- The agent reaches only the addresses you list, and nothing else. The list is in a file on the agent's own machine. The server and the app cannot change it.
- The SSH connection is encrypted between your device and the machine. The Tildeck server and the agent pass the bytes on and cannot read them. They see which address was opened, when, and how much was sent.
- Only approved devices of your own account can use the agent.

You need a machine that is always on, with Docker Engine and Docker Compose 2.24 or later, on an x86-64 or 64-bit ARM processor. A Raspberry Pi with a 64-bit system is enough. It must reach your Tildeck server over HTTPS and the machines on your list.

## 1. Add the agent in Tildeck

In the app, open Settings, Account and sync, Relay agents. Add a relay agent and give it a name, such as `Home` or `Office`. The app shows its token once. Copy it: neither the app nor the server can show it again.

Run one agent for each place, and add each one on its own, so each has its own token. An account can have 10. Do not use one token in two places: the agents would take turns, and a connection would go through the one that connected last.

## 2. Get the files

Use the release of your Tildeck server. Everything lives in `~/tildeck-agent`.

```bash
(
  set -eu
  version=0.1.0
  mkdir -p ~/tildeck-agent
  cd ~/tildeck-agent
  for file in docker-compose.yml .env.example; do
    if test -e "$file"; then continue; fi
    curl -fsSL -o "$file.part" "https://raw.githubusercontent.com/Tildeck/tildeck/v$version/agent/$file"
    mv "$file.part" "$file"
  done
  if test -e .env; then echo ".env exists. Nothing was changed."; exit 0; fi
  umask 077
  cp .env.example .env
)
```

## 3. Fill in the configuration

Open `~/tildeck-agent/.env` in an editor. It has four lines:

| Line | Value |
|---|---|
| `TILDECK_VERSION` | The release of your Tildeck server |
| `TILDECK_SERVER` | The address of your Tildeck server, such as `https://sync.example.com` |
| `TILDECK_AGENT_TOKEN` | The token from step 1 |
| `TILDECK_ALLOW` | The addresses that your devices may reach through this agent |

`TILDECK_ALLOW` holds one address or name with its port for each machine, separated by commas:

```
TILDECK_ALLOW=192.168.1.10:22,nas.lan:2222
```

Ranges and wildcards do not work, so the list always says exactly what can be reached. In the app, a host must have the address as it is written here: `nas.lan` in the list does not allow the IP address of the same machine. The agent looks names up on its own network, so names that only your router knows work. An IPv6 address goes in brackets and needs a Docker network with IPv6 turned on.

## 4. Start

```bash
(
  set -eu
  cd ~/tildeck-agent
  docker compose up -d --wait
  docker compose logs --no-log-prefix --tail 5 agent
)
```

`--wait` returns when the server has accepted the agent. When it reports a failure, the log says why:

```bash
(
  set -eu
  cd ~/tildeck-agent
  docker compose logs --no-log-prefix --tail 20 agent
)
```

After a change to `.env`, run the first block again. Connections that are open through the agent end when it restarts.

## Update

Update the agent after the server. This uses the new release in the first line:

```bash
(
  set -eu
  version=0.2.0
  cd ~/tildeck-agent
  docker pull "ghcr.io/tildeck/tildeck-agent:$version"
  sed -i "s/^TILDECK_VERSION=.*/TILDECK_VERSION=$version/" .env
  docker compose up -d --wait
)
```

## Remove

Remove the agent in the app. Its token stops working at once, and connections that are open through it end within about 15 seconds. Then delete the container:

```bash
(
  set -eu
  cd ~/tildeck-agent
  docker compose down
)
```

## Good to know

- **A token that leaked.** Remove the agent in the app and add a new one. Whoever holds the token can take this agent's place: they learn which addresses your devices ask for, and they can answer in place of your machines. They cannot read your vault or reach your network. Tildeck checks the host key of every SSH server, so an answer from another machine shows as a changed host key.
- **An agent cannot get another name or a new token**, and its token does not expire. To change either, add a new agent and remove the old one.
- **A restart of the Tildeck server ends every connection through it**, such as during an update. The agent connects again by itself, usually within half a minute.
- **When you lose the right to a connection, it ends.** After a device is signed out or revoked, or the agent is removed, or the account is disabled, no new connection opens, and open ones end within about 15 seconds.
- **The operator of the server can turn relay agents off**, sees the names of your agents and when they were last connected, and can remove one. The server's activity log has a line for each connection with the account, the device, the agent, and the address, and one for each address that was refused because it is not on the list.
- **An account can have 100 connections at one time**, with one for each agent that is online, and can open 300 in 15 minutes.
- Only SSH, and what runs inside it such as SFTP, goes through a relay agent. Telnet and Mosh do not.

## When something is wrong

| What the log says | What to do |
|---|---|
| `Refusing to start` | A value in `.env` is missing or not valid. The line names it |
| `The server refused this agent's token` | The agent was removed in the app, or the token was not copied whole. Add a new agent |
| `Relay agents are turned off on this server` | Only the operator of the server can turn them on |
| `has no relay (403)` | The server is older than relay agents. The operator updates it |
| `The proxy in front of the server must pass them on` | The server's HTTPS proxy does not pass WebSocket connections on. The operator adds the lines from the [server's guide](deployment.md#4-put-https-in-front) |
| `The server's address redirects to another one` | Put the address that your browser shows in the end in `TILDECK_SERVER` |
| `Could not connect to the server` | The agent's machine does not reach the server. When both are on the same network, see below |
| `it is not in TILDECK_ALLOW` | Add the address to the list exactly as the host in the app has it, and start the agent again |
| `Could not reach` | The address is allowed, but the machine did not answer within 10 seconds: it is off, or the port is wrong, or a firewall is in the way |

**The Tildeck server is on the same network.** Some routers do not let a machine reach its own network through the public address. Then tell the agent the server's local address. This creates `docker-compose.override.yml`, which Docker Compose reads together with `docker-compose.yml`. Write your server's name and its local address in place of the ones here:

```bash
(
  set -eu
  cd ~/tildeck-agent
  if test -e docker-compose.override.yml; then echo "docker-compose.override.yml exists. Nothing was changed."; exit 0; fi
  cat > docker-compose.override.yml <<'EOF'
services:
  agent:
    extra_hosts:
      - sync.example.com:192.168.1.5
EOF
  docker compose up -d --wait
)
```
