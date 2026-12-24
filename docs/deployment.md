# Running a Tildeck server

This guide is for the person who runs the sync server. It covers a first start, the HTTPS reverse proxy, backups, restores, and upgrades. Every command block can be run in full, from top to bottom, also a second time: a block stops at the first step that fails and never overwrites a file it did not create.

You need a Linux host with Docker Engine and Docker Compose 2.24 or later, `curl`, `openssl`, a DNS name that points to the host, and a reverse proxy that serves HTTPS for that name. The Android app refuses unencrypted connections, and passwords must not cross a network in the clear.

The server is one container that also serves the admin panel. It keeps nothing outside PostgreSQL. Run one server container per database, with one process: sign-in limits and the first setup token live in its memory.

## 1. Get the files

Set the release you want in the first line. The [releases page](https://github.com/Tildeck/tildeck/releases) lists them. Everything lives in `~/tildeck`.

```bash
(
  set -eu
  version=0.1.0
  mkdir -p ~/tildeck
  cd ~/tildeck
  for file in docker-compose.yml .env.example; do
    if test -e "$file"; then continue; fi
    curl -fsSL -o "$file.part" "https://raw.githubusercontent.com/Tildeck/tildeck/v$version/$file"
    mv "$file.part" "$file"
  done
  ls -A
)
```

## 2. Create the configuration

This writes `.env` once, readable only by you, with a random database password and a random encryption key. Set the same release in the first line.

```bash
(
  set -eu
  version=0.1.0
  cd ~/tildeck
  if test -e .env; then echo ".env exists. Nothing was changed."; exit 0; fi
  umask 077
  VERSION=$version PASSWORD=$(openssl rand -hex 32) KEY=$(openssl rand -hex 32) awk '
    /^TILDECK_VERSION=/ { print "TILDECK_VERSION=" ENVIRON["VERSION"]; next }
    /^POSTGRES_PASSWORD=/ { print "POSTGRES_PASSWORD=" ENVIRON["PASSWORD"]; next }
    /^DATABASE_URL=/ { sub(/:change-me@/, ":" ENVIRON["PASSWORD"] "@"); print; next }
    /^CONFIG_ENCRYPTION_KEY=/ { print "CONFIG_ENCRYPTION_KEY=" ENVIRON["KEY"]; next }
    { print }
  ' .env.example > .env.new
  mv -n .env.new .env
  echo "Created .env."
)
```

Keep a copy of `.env` somewhere other than this host. Without `CONFIG_ENCRYPTION_KEY`, a restored database cannot read its settings, and administrators and users with two-factor sign-in cannot sign in.

To use a PostgreSQL server you already run instead of the bundled one, do [that section](#use-a-postgresql-server-you-already-run) now. If your proxy is a container, do [that section](#a-reverse-proxy-in-a-container) too.

## 3. Start

```bash
(
  set -eu
  cd ~/tildeck
  docker compose up -d --wait
  docker compose ps
)
```

The first start creates the database. `--wait` returns when the server and the database are healthy, which takes up to a minute. When it reports a failure, `docker compose logs server` says why. The server refuses to start with a placeholder password or key, or with a value in `.env` that a setting does not accept.

## 4. Put HTTPS in front

The server listens on `127.0.0.1:8080`. Give it a host name of its own: it does not work under a path such as `/tildeck`. The proxy must

- pass requests of up to 16 MiB, which is how large one upload of changes can be. nginx allows only 1 MiB by default.
- set `X-Forwarded-For` to the client's address, in place of what the client sent. The limits on sign-in attempts are counted per client address, and the server takes the address from there.
- wait 60 seconds for an answer, the default of every common proxy. The server keeps no request open to wait for changes, and an answer to a sync carries about 8 MiB at most, so nothing needs a longer limit or WebSocket support.

nginx, inside the `server` block that holds your certificate:

```nginx
client_max_body_size 16m;

location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

Caddy sets the headers and gets the certificate itself:

```caddyfile
sync.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

With a CDN in front of the proxy, configure the proxy to take the client's address from the CDN: `real_ip_header` and `set_real_ip_from` in nginx, `trusted_proxies` in Caddy.

The server believes `X-Forwarded-For` only from loopback and private addresses, Docker's networks included. When the proxy reaches the server from a public address, put that address in `TRUSTED_PROXIES` in `.env`. The value replaces the default, so list everything you need, separated by commas. Set `TILDECK_BIND` to another address than `127.0.0.1` only when the proxy runs on another host, and only on a network where nobody else can reach the port.

To check it, open the site from your phone, off your own network, and look at the last requests in the server's log. They must show your phone's public address, not the proxy's:

```bash
(
  set -eu
  cd ~/tildeck
  docker compose logs --no-log-prefix --tail 500 server | grep -v '/api/health/' | grep 'HTTP/' | tail -n 5
)
```

## 5. Create the first administrator

Open the site in a browser. It asks for the one-time setup token that the server printed to its log:

```bash
(
  set -eu
  cd ~/tildeck
  docker compose logs --no-log-prefix server | grep 'setup token' | tail -n 1
)
```

Each start prints a new token until the first administrator exists, and only the last one works.

Then open **Settings** in the panel and set the public address, `https://` included, and the mail server. The **Checks** list on the overview shows what is still missing. Registration is closed until you change it: choose invitations or open registration, and send people the public address. Without a mail server everything works except the messages: accounts are created by invitation only, a new device is approved from another device, and you change an account's email address for its owner in the panel.

## Backups

The database holds everything. This writes a checked dump into `~/tildeck/backups`:

```bash
(
  set -eu
  cd ~/tildeck
  umask 077
  mkdir -p backups
  file=backups/tildeck-$(date -u +%Y%m%dT%H%M%SZ).dump
  docker compose exec -T postgres sh -c 'pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > "$file.part"
  docker compose exec -T postgres pg_restore --list < "$file.part" > /dev/null
  mv "$file.part" "$file"
  ls -l "$file"
)
```

Run it every day, for example from cron, and copy the dumps and `.env` to another machine. A dump contains no readable vault, but it does contain email addresses, device names, and password hashes, so treat it as private.

## Restore

This restores the newest dump in `~/tildeck/backups`. It works on the same host and on a new one that has the same `.env`, after step 3. The data it replaces is kept in the database server under another name, which the last line prints. If a step fails, the server starts again with the data it had.

```bash
(
  set -eu
  cd ~/tildeck
  file=$(ls -1 backups/tildeck-*.dump | tail -n 1)
  test -s "$file"
  stamp=$(date -u +%Y%m%d%H%M%S)
  in_postgres() { docker compose exec -T -e STAMP="$stamp" postgres sh -c "$1"; }
  keep_the_earlier_data() {
    docker compose up -d --wait
    echo "Not restored. The server runs with the data it had."
    in_postgres 'dropdb --if-exists -U "$POSTGRES_USER" "restore_$STAMP"'
  }
  trap keep_the_earlier_data EXIT
  in_postgres 'createdb -U "$POSTGRES_USER" -T template0 "restore_$STAMP"'
  in_postgres 'pg_restore --exit-on-error --no-owner -U "$POSTGRES_USER" -d "restore_$STAMP"' < "$file"
  docker compose stop server
  in_postgres 'psql -v ON_ERROR_STOP=1 -1 -q -o /dev/null -U "$POSTGRES_USER" -d postgres \
    -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname <> current_database()" \
    -c "ALTER DATABASE \"$POSTGRES_DB\" RENAME TO \"before_$STAMP\"" \
    -c "ALTER DATABASE \"restore_$STAMP\" RENAME TO \"$POSTGRES_DB\""'
  trap - EXIT
  docker compose up -d --wait
  echo "Restored $file. The earlier data is in the database before_$stamp."
)
```

After a restore, devices that had synced newer changes say that the server went back, and offer to send what they have. Accounts that were deleted after the dump was made exist again: delete them again in the panel.

## Upgrade

Read the release notes, make a backup, then run this with the new release in the first line:

```bash
(
  set -eu
  version=0.2.0
  cd ~/tildeck
  test -n "$(find backups -name 'tildeck-*.dump' -mtime -1)" || { echo "Make a backup first. Nothing was changed."; exit 1; }
  docker pull "ghcr.io/tildeck/tildeck-server:$version"
  sed -i "s/^TILDECK_VERSION=.*/TILDECK_VERSION=$version/" .env
  docker compose up -d --wait
  docker compose ps
)
```

The server updates the database when it starts. A release that also changes `docker-compose.yml` or `.env.example` says so in its notes.

An older release refuses to start on a database that a newer one updated. To go back, set the old `TILDECK_VERSION` in `.env`, then restore the dump you made before the upgrade.

A new major version of PostgreSQL does not read the files of the old one. When a release moves the bundled PostgreSQL to a new major version, make a backup, replace `docker-compose.yml` with the new one, set `POSTGRES_DATA_DIR` in `.env` to a new directory such as `./data/postgres-19`, run step 3, which starts with an empty database, and then restore. The old version's files stay in the old directory until you delete them.

## Use a PostgreSQL server you already run

The server works with PostgreSQL 16 or later. Create a user and an empty database that it owns, on that server:

```bash
createuser --pwprompt tildeck && createdb --owner=tildeck tildeck
```

Then leave the bundled database out. This creates `docker-compose.override.yml`, which Docker Compose reads together with `docker-compose.yml`:

```bash
(
  set -eu
  cd ~/tildeck
  if test -e docker-compose.override.yml; then echo "docker-compose.override.yml exists. Nothing was changed."; exit 0; fi
  cat > docker-compose.override.yml <<'EOF'
services:
  server:
    depends_on: !reset []
    extra_hosts:
      - host.docker.internal:host-gateway
  postgres: !reset null
EOF
  docker compose config --services
)
```

The last line must print `server` only. In `.env`, set `DATABASE_URL` to your server, and leave the `POSTGRES_` lines as they are:

- The form is `postgresql+asyncpg://tildeck:change-me@HOST:5432/tildeck`, with your password and host name in it. Write special characters in the password percent-encoded, such as `%40` for `@`.
- For a PostgreSQL on this same host, use `host.docker.internal` as the host. It must listen on Docker's bridge address, and `pg_hba.conf` must allow Docker's networks.
- To require an encrypted connection, add `?ssl=require` at the end.
- Connect to PostgreSQL itself, not through PgBouncer in transaction mode: the server holds a session lock while it updates the database.

Back up and restore that database with the tools you use for the others. The commands above are for the bundled one.

## A reverse proxy in a container

A proxy that runs in Docker cannot reach `127.0.0.1` on the host. Connect the server to the proxy's network instead, here one called `proxy`. If you already have a `docker-compose.override.yml`, merge these lines into it by hand:

```bash
(
  set -eu
  cd ~/tildeck
  if test -e docker-compose.override.yml; then echo "docker-compose.override.yml exists. Nothing was changed."; exit 0; fi
  cat > docker-compose.override.yml <<'EOF'
services:
  server:
    networks:
      - proxy
networks:
  proxy:
    external: true
EOF
  docker compose config --quiet
)
```

The proxy then reaches the server at `http://tildeck-server:8080`.

## When something is wrong

| What you see | What to do |
|---|---|
| The server container restarts | `docker compose logs server` names the reason in its last lines |
| `password authentication failed` | The password in `DATABASE_URL` is not the database's. The bundled database keeps the password it was first started with, whatever `.env` says later |
| `stored settings cannot be decrypted` | `CONFIG_ENCRYPTION_KEY` is not the one this database was used with. Put the original back |
| `Can't locate revision identified by` | This release is older than the one that last updated the database. Go forward again, or go back as in [Upgrade](#upgrade) |
| Everybody gets "too many attempts" at once | The server sees one address for all clients. Fix `X-Forwarded-For` or `TRUSTED_PROXIES` (step 4) |
| Syncing a large vault fails with status 413 | The proxy's limit on request size is below 16 MiB |
| A user lost the authenticator | Turn two-factor sign-in off on the user's page in the panel, after checking that it is really them |
| You lost the administrator's password or authenticator | Start the setup over with the block below. Accounts, vaults, and settings stay |

```bash
(
  set -eu
  cd ~/tildeck
  docker compose exec -T server python -m app.reset_administrators
  docker compose restart server
  docker compose up -d --wait
  docker compose logs --no-log-prefix server | grep 'setup token' | tail -n 1
)
```
