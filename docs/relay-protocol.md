# Relay protocol

How a device reaches an SSH server through a relay agent, for people who change the app, the server (`server/app/relay.py`, `server/app/routers/relay.py`), or the agent (`agent/tildeck_agent.py`). The WebSocket connections are not in `server/openapi.json`, because OpenAPI cannot describe them. The requests that add, list, and remove agents are there.

A device and an agent both connect to the server, and the server copies bytes between them. The bytes are the SSH connection itself, encrypted between the device and the SSH server.

```mermaid
flowchart LR
  app[App] -- "/api/relay/connect" --> server[Server]
  agent[Relay agent] -- "/api/relay/agent, waits for work" --> server
  agent -- "/api/relay/streams/{id}, one for each connection" --> server
  agent -- TCP --> ssh[SSH server]
```

All three are WebSocket connections over the server's normal HTTPS address, without compression. Bytes travel in binary messages, everything else in JSON text messages. A message holds at most 64 KiB; send bytes in pieces of up to 32 KiB. Each side stops reading while the other side does not take its bytes, so a slow peer slows its own connection only.

The server sends a ping 20 seconds after the last answer. The app and the agent answer it as every WebSocket library does by itself. The server gives up on a peer that has not answered for 10 minutes, so a device that sleeps for less keeps its connection. Until the answer comes the server sends no other ping, so a proxy in front of it must allow the same silence ([docs/deployment.md](deployment.md#4-put-https-in-front)).

## A device connects: `/api/relay/connect`

The handshake carries the headers of every other request of the app: `Authorization: Bearer <device token>` and `Tildeck-Protocol: 1`. The server always accepts the handshake, and then answers inside the connection.

1. The app sends one text message within 15 seconds: `{"agent_id": "...", "host": "192.168.1.10", "port": 22}`. An IPv6 address goes without brackets.
2. The server asks the agent to connect to that address, and waits up to 15 seconds for it.
3. The server answers with one text message:
   - `{"status": "connected"}`: every binary message from here on is the TCP connection to the SSH server.
   - `{"error": "<code>"}`, the error body of the HTTP API, and then it closes.
4. A close ends the TCP connection, in both directions. When the server ends a connection because the right to it is gone, it first sends a text message `{"error": "<code>"}`. A close without it means that the SSH server or the agent ended the connection.

The server can refuse before it reads the message of step 1, so the app must read answers from the start. The app's own time limit must be longer than 15 seconds.

| Code | Meaning | Worth trying again |
|---|---|---|
| `unauthorized`, `account_disabled`, `account_deletion_scheduled`, `email_not_verified`, `totp_setup_required`, `unsupported_protocol` | As in every other request: the device may not sync | No |
| `relay_disabled` | The operator turned relay agents off | No |
| `relay_agent_not_found` | The account has no such agent, or it was removed | No |
| `relay_agent_offline` | The agent is not connected, or did not answer in time | Yes |
| `relay_address_not_allowed` | The address is not in the agent's list | No |
| `relay_address_unreachable` | The agent got no connection to the address | Yes |
| `relay_too_many_connections` | The account has 100 connections open or waiting | After closing one |
| `rate_limited` | The account opened 300 connections in 15 minutes | Later |
| `invalid_request` | The message of step 1 is missing or not valid | No |
| `database_unavailable` | The server cannot check the right to connect | Yes |

A server older than relay agents refuses the handshake with an empty 403 answer. A reverse proxy that does not pass WebSocket connections on usually leads to 404. An app can ask `relay_agents_available` in `GET /api/account` first: an older server leaves it out.

## An agent waits for work: `/api/relay/agent`

The handshake carries `Authorization: Bearer <agent token>`. An agent sends no `Tildeck-Protocol` header: it does not take part in sync. A refusal is the HTTP answer to the handshake, with the error body: 401 `unauthorized`, 403 `account_disabled`, `account_deletion_scheduled`, or `relay_disabled`, and 429 `relay_too_many_connections`.

- The server sends `{"stream": "<id>", "host": "...", "port": 22}` for each connection a device asks for.
- The agent sends `{"status": "alive"}` every 20 seconds. The server drops a connection that has been silent for 60 seconds.
- The agent checks the address against its own list. When it refuses, or gets no connection within 10 seconds, it sends `{"stream": "<id>", "error": "relay_address_not_allowed"}` or `"relay_address_unreachable"`.

When one agent has more than one connection open, for example right after its network changed, the server uses the newest. Both sides ignore messages and fields they do not know, so either can be updated first.

## An agent carries a connection: `/api/relay/streams/{id}`

With the TCP connection to the SSH server open, the agent opens one more WebSocket connection for that stream, with the same token. The id works once, for that agent, and only while the device waits: anything else gets 404 `not_found`. Every message is binary, and a close on either side ends the TCP connection.

## Limits and rights

- The server checks the device, the account, and the agent before every connection, and again every 15 seconds for the open ones. When the database does not answer, open connections continue, and new ones are refused.
- An account can have 10 agents, and 100 connections counted over devices that connect or wait and agents that are online.
- The server writes the activity log entry `relay_connected` before it answers `connected`, and refuses the connection when it cannot. An address that is not in the agent's list gets the entry `relay_refused`.
- Open connections live in the memory of the one server process. A restart ends them, and each agent connects again.
