# Running a Tildeck server

This guide is for the person who runs the sync server. It covers a first start, the HTTPS reverse proxy, backups, restores, and upgrades. Every command block can be run in full, from top to bottom: it stops at the first step that fails. A block that creates a file leaves one that exists as it is.

You need a Linux host with Docker Engine and Docker Compose 2.24 or later, `curl`, `openssl`, a DNS name that points to the host, and a reverse proxy that serves HTTPS for that name. The Android app refuses unencrypted connections, and passwords must not cross a network in the clear.

The server is one container that also serves the admin panel. It keeps nothing outside PostgreSQL. Run one server container per database, with one process: sign-in limits, the first setup token, and the connections of [relay agents](relay-agent.md) live in its memory.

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
  password=$(openssl rand -hex 32)
  key=$(openssl rand -hex 32)
  test "${#password}" -eq 64
  test "${#key}" -eq 64
  new=$(mktemp .env.new.XXXXXX)
  trap 'rm -f "$new"' EXIT
  VERSION=$version PASSWORD=$password KEY=$key awk '
    /^TILDECK_VERSION=/ { print "TILDECK_VERSION=" ENVIRON["VERSION"]; next }
    /^POSTGRES_PASSWORD=/ { print "POSTGRES_PASSWORD=" ENVIRON["PASSWORD"]; next }
    /^DATABASE_URL=/ { sub(/:change-me@/, ":" ENVIRON["PASSWORD"] "@"); print; next }
    /^CONFIG_ENCRYPTION_KEY=/ { print "CONFIG_ENCRYPTION_KEY=" ENVIRON["KEY"]; next }
    { print }
  ' .env.example > "$new"
  ln "$new" .env
  echo "Created .env."
)
```

Keep a copy of `.env` somewhere other than this host. With another `CONFIG_ENCRYPTION_KEY`, the server does not start on a restored database.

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

The first start creates the database. `--wait` returns when the server and the database are healthy, which takes up to a minute. When it reports a failure, `docker compose logs server` says why. The server refuses to start while a password or key in `.env` is still the placeholder `change-me`, or when a setting there has a value it does not accept.

## 4. Put HTTPS in front

The server listens on `127.0.0.1:8080`. Give it a host name of its own: it does not work under a path such as `/tildeck`. The proxy must

- pass requests of up to 16 MiB, which is how large one upload of changes can be. nginx allows only 1 MiB by default.
- set `X-Forwarded-For` to the client's address, in place of what the client sent. The limits on sign-in attempts are counted per client address, and the server takes the address from there.
- pass WebSocket connections on under `/api/relay/`. Only [relay agents](relay-agent.md) use them: with these, people reach their SSH servers behind a router. Without it everything else works. Let these connections be silent for 15 minutes: a phone that sleeps answers nothing, and with a limit of 60 seconds its SSH session ends after about 80 seconds. The server itself gives up on a silent device after 10 minutes.
- wait 60 seconds for an answer, the default of every common proxy. The server keeps no request open to wait for changes, so nothing else needs a longer limit. A device receives changes in answers of about 8 MiB at most. So does the answer to an upload, which repeats the server's copy of entries it refused: what does not fit is sent again.

nginx, inside the `server` block that holds your certificate:

```nginx
client_max_body_size 16m;

location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
}

location /api/relay/ {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 15m;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

Caddy sets the headers, passes WebSocket connections on, and gets the certificate itself:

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

Then open **Settings** in the panel and set the public address, `https://` included, and the mail server. The mail server's name, user name, and password come from your mail provider: use a mailbox or an app password made for Tildeck. The panel stores the password encrypted and never shows it again. The same settings can come from the `SMTP_` lines in `.env` instead, which then win over the panel. A password in `.env` is used only when the server, port, and security mode are not set in the panel, so set them in `.env` too. The **Checks** list on the overview shows what is still missing.

Registration is closed until you change it: choose invitations or open registration, and send people the public address. Without a mail server everything works except the messages: accounts are created by invitation only, a new device is approved from another device, and you change an account's email address for its owner in the panel.

People can run [relay agents](relay-agent.md) to reach SSH servers behind a router through this server. The server passes the encrypted SSH connection on, so the traffic of those connections goes through it, twice. **Relay agents** in **Settings** turns this off for everyone. The page of each user lists their agents, where you can remove one, and the activity log has a line for each connection with its device, agent, and address. The limits, 10 agents and 100 connections at one time for each account, cannot be changed. A restart or an update of the server ends the connections that are open.

People can have the server back up their vaults every day to storage of their own: S3, SFTP, FTP, or WebDAV. The server connects to the addresses that they enter, also on its own network, and keeps the access details encrypted in the database. **Vault backups** in **Settings** turns this off for everyone and deletes nothing. These backups hold one vault each. They do not replace the [backup of the server](#backups).

When an upload to S3 is cut off, for example by a restart of the server, its parts can stay in the bucket unseen and cost money. A lifecycle rule of the bucket that deletes incomplete multipart uploads after a day prevents this. On other storage, a file that was cut off can stay in the folder, and the server does not list it.

## Backups

The database holds everything. This creates `~/tildeck/backup.sh`, once:

```bash
(
  set -eu
  cd ~/tildeck
  if test -e backup.sh; then echo "backup.sh exists. Nothing was changed."; exit 0; fi
  new=$(mktemp backup.sh.XXXXXX)
  trap 'rm -f "$new"' EXIT
  cat > "$new" <<'EOF'
#!/bin/bash
set -eu
cd ~/tildeck
umask 077
mkdir -p backups
new=$(mktemp backups/new.XXXXXX)
trap 'rm -f "$new"' EXIT
docker compose exec -T postgres sh -c 'pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > "$new"
docker compose exec -T postgres pg_restore -f /dev/null < "$new"
file=backups/tildeck-$(date -u +%Y%m%dT%H%M%SZ).dump
mv "$new" "$file"
ls -l "$file"
EOF
  chmod 700 "$new"
  ln "$new" backup.sh
)
```

This makes a backup in `~/tildeck/backups` and prints its name:

```bash
~/tildeck/backup.sh
```

The script keeps a dump only after `pg_restore` has read all of it, so a file that is cut off or that PostgreSQL cannot read never counts as a backup. This proves that the file is complete and readable, not that a restore of it works. A file named `new.` and six more characters is left from a run that was cut off: delete it.

Run the script every day, for example from cron, and copy the dumps and `.env` to another machine. A dump contains no readable vault, but it does contain email addresses, device names, and password hashes, so treat it as private.

## Restore

This restores the newest dump in `~/tildeck/backups`. To restore another one, write its name in the line that starts with `file=`. It works on the same host and on a new one that has the same `.env`, after step 3.

```bash
(
  set -euo pipefail
  cd ~/tildeck
  trap '' HUP
  {
    file=$(ls -1 backups/tildeck-*.dump | tail -n 1)
    exec 9< docker-compose.yml
    flock -n 9 || { echo "Another restore is running. Nothing was changed."; exit 1; }
    docker compose pull --policy missing server
    was=$(docker compose ps --status running --format '{{.Image}}' server | sed 's/.*://')
    id=$(openssl rand -hex 8)
    in_postgres() { docker compose exec -T postgres sh -c "export PGUSER=\"\$POSTGRES_USER\"; $1"; }
    put_in_place() {
      stopped=yes; docker compose stop server
      in_postgres "psql -v ON_ERROR_STOP=1 -1 -qo /dev/null -d postgres -v live=\"\$POSTGRES_DB\" -v next=$1 -v aside=$2 -f -" <<'SQL'
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN (:'live', :'next');
ALTER DATABASE :"live" RENAME TO :"aside";
ALTER DATABASE :"next" RENAME TO :"live";
SQL
    }
    go_back() {
      echo "The restore failed."
      databases=$(in_postgres 'psql -At -d postgres -c "SELECT datname FROM pg_database"')
      if echo "$databases" | grep -qx "before_$id"; then
        docker compose logs --no-log-prefix --tail 5 server
        put_in_place "before_$id" "restore_$id"
      fi
      in_postgres "dropdb restore_$id" || echo "The database restore_$id is left over."
      if test "${stopped:+$was}"; then TILDECK_VERSION=$was docker compose up -d --wait; fi
      echo "Not restored. The data is what it was. Running: ${was:-no server}. In .env: $(grep ^TILDECK_VERSION= .env)"
    }
    in_postgres "createdb -T template0 restore_$id"
    trap go_back EXIT
    in_postgres "pg_restore --exit-on-error --no-owner -d restore_$id" < "$file"
    in_postgres "psql -v ON_ERROR_STOP=1 -qd restore_$id -f -" <<'SQL'
UPDATE accounts SET revision = greatest(revision, (extract(epoch FROM now()) * 1e6)::bigint);
DO $$ BEGIN
  IF to_regclass('restore_number') IS NOT NULL THEN UPDATE restore_number SET value = gen_random_uuid(); END IF;
END $$;
SQL
    put_in_place "restore_$id" "before_$id"
    docker compose up -d --wait
    trap - EXIT
    echo "Restored $file. The earlier data is in the database before_$id."
  } 2>&1 | tee -ia restore.log
)
```

It goes on when the connection to the host breaks, and `~/tildeck/restore.log` keeps the lines it prints. The last line says how it ended:

- **Restored**: the server is healthy on the restored data. The data it replaced stays in the database server under the name in that line.
- **Not restored**: a step failed, or the server did not become healthy on the restored data. The server has the data it had before, and the release that ran before still runs, or runs again. If none ran, none runs now. The lines before it say what failed.
- Neither: the lines before it say what failed. Without a line that starts with "The restore failed", nothing was changed, unless the block itself was cut off, for example with Ctrl-C or by a restart of the host. When something was changed or you are not sure, run step 3: it starts the server or shows why it cannot start. Then restore again. No data was deleted: what the server had is in its database, or in one whose name starts with `before_`.

If you changed `TILDECK_VERSION` in `.env` for this restore and it did not end with "Restored", first set it back to the release that ran before: the next start uses the one named there.

The earlier data stays until you delete it, with accounts in it that were deleted since. To delete it, put its name in place of the one here:

```bash
(
  set -eu
  cd ~/tildeck
  docker compose exec -T postgres sh -c 'dropdb -U "$POSTGRES_USER" before_0123456789abcdef'
)
```

A restore does not reach the devices, and most of them say nothing about it. A device tells its user that the server has older data only when it sends a change to an entry, or the deletion of one, whose latest version the server lost. That change then waits, and **Upload this device's copy** sends the entries that wait, not the whole vault. New entries go through without a message. A device that has nothing to send shows no message and keeps what it has. It gets what other devices change after the restore, because the block above sets each account's change counter to the current time in microseconds, which is past every number a device has seen, but it can keep its own version of an entry that the server lost and another device then changed.

To put a whole vault back, its owner chooses one device, the one with the newest data. A device that signs out and in again needs approval, from another signed-in device or by email. The account has the master password and the recovery key that it had when the dump was made. Which way to take depends on the approval:

- When another device of the account still syncs with the restored server, or the server sends email and the panel shows the account's address as confirmed, choose **Sign out of sync** in the app's sync settings and sign in again.
- Otherwise the owner needs the recovery key, and must not sign out without it. With the key at hand, choose **Sign out of sync**, lock the app, and choose **Forgot your master password?** on the unlock screen. This sets a new master password, needs no approval, and signs out every other device.

Then choose **Upload this device's copy** if it is offered. Do this on one device only: another one could replace newer entries with its older ones.

Accounts that were deleted after the dump was made exist again: delete them again in the panel. Accounts that you cut off from a team after that have the team again: cut them off again too.

## Upgrade

Read the release notes, then run this with the new release in the first line. It starts with `backup.sh` from [Backups](#backups), and changes nothing when that fails:

```bash
(
  set -eu
  version=0.2.0
  cd ~/tildeck
  ./backup.sh
  docker pull "ghcr.io/tildeck/tildeck-server:$version"
  sed -i "s/^TILDECK_VERSION=.*/TILDECK_VERSION=$version/" .env
  docker compose up -d --wait
  docker compose ps
)
```

The server updates the database when it starts. A release that also changes `docker-compose.yml` or `.env.example` says so in its notes.

These updates run forward only. No command undoes one, and an older release refuses to start on a database that a newer one updated. To go back, set the old `TILDECK_VERSION` in `.env`, then [restore](#restore) the dump whose name the upgrade printed. What reached the server after that dump is then missing from it.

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
  new=$(mktemp docker-compose.override.XXXXXX)
  trap 'rm -f "$new"' EXIT
  cat > "$new" <<'EOF'
services:
  server:
    depends_on: !reset []
    extra_hosts:
      - host.docker.internal:host-gateway
  postgres: !reset null
EOF
  docker compose -f docker-compose.yml -f "$new" config --services
  ln "$new" docker-compose.override.yml
)
```

The last line must print `server` only. In `.env`, set `DATABASE_URL` to your server, and leave the `POSTGRES_` lines as they are:

- The form is `postgresql+asyncpg://tildeck:change-me@HOST:5432/tildeck`, with your password and host name in it. Write special characters in the password percent-encoded, such as `%40` for `@`.
- For a PostgreSQL on this same host, use `host.docker.internal` as the host. It must listen on Docker's bridge address, and `pg_hba.conf` must allow Docker's networks.
- To require an encrypted connection, add `?ssl=require` at the end.
- Connect to PostgreSQL itself, not through PgBouncer in transaction mode: the server holds a session lock while it updates the database.

Back up and restore that database with the tools you use for the others: `backup.sh` and the restore above are for the bundled one. Write your own backup command into `~/tildeck/backup.sh`, because the upgrade runs it and goes on only when it succeeds.

After a restore, run this in the restored database before the server starts on it, for the devices that have seen more than the backup holds, as [Restore](#restore) explains:

```sql
UPDATE accounts SET revision = greatest(revision, (extract(epoch FROM now()) * 1e6)::bigint);
DO $$ BEGIN
  IF to_regclass('restore_number') IS NOT NULL THEN UPDATE restore_number SET value = gen_random_uuid(); END IF;
END $$;
```

## A reverse proxy in a container

A proxy that runs in Docker cannot reach `127.0.0.1` on the host. Connect the server to the proxy's network instead, here one called `proxy`. If you already have a `docker-compose.override.yml`, merge these lines into it by hand:

```bash
(
  set -eu
  cd ~/tildeck
  if test -e docker-compose.override.yml; then echo "docker-compose.override.yml exists. Nothing was changed."; exit 0; fi
  new=$(mktemp docker-compose.override.XXXXXX)
  trap 'rm -f "$new"' EXIT
  cat > "$new" <<'EOF'
services:
  server:
    networks:
      - proxy
networks:
  proxy:
    external: true
EOF
  docker compose -f docker-compose.yml -f "$new" config --quiet
  ln "$new" docker-compose.override.yml
)
```

The proxy then reaches the server at `http://tildeck-server:8080`.

## When something is wrong

| What you see | What to do |
|---|---|
| The server container restarts | `docker compose logs server` names the reason in its last lines |
| `password authentication failed` | The password in `DATABASE_URL` is not the database's. The bundled database keeps the password it was first started with, whatever `.env` says later |
| `stored values cannot be decrypted` | `CONFIG_ENCRYPTION_KEY` is not the one this database was used with. Put the original back. If it is lost for good, see [below](#the-encryption-key-is-lost) |
| `Can't locate revision identified by` | This release is older than the one that last updated the database. Go forward again, or go back as in [Upgrade](#upgrade) |
| Everybody gets "too many attempts" at once | The server sees one address for all clients. Fix `X-Forwarded-For` or `TRUSTED_PROXIES` (step 4) |
| Syncing a large vault fails with status 413 | The proxy's limit on request size is below 16 MiB |
| Relay agents do not connect, and their log says that the proxy must pass WebSocket connections on | Add the part for `/api/relay/` from step 4 to the proxy |
| A user lost the authenticator | Turn two-factor sign-in off on the user's page in the panel, after checking that it is really them |
| You lost the administrator's password or authenticator | Start the setup over with the block below. Accounts, vaults, and settings stay |

```bash
(
  set -eu
  cd ~/tildeck
  docker compose run --rm -T server python -m app.reset_administrators
  docker compose restart server
  docker compose up -d --wait
  docker compose logs --no-log-prefix server | grep 'setup token' | tail -n 1
)
```

### The encryption key is lost

First look for `CONFIG_ENCRYPTION_KEY` in every copy of `.env`: with the original key, nothing below is needed. Without it, the settings stored in the panel and every two-factor secret cannot be read again. Vaults are not affected, because this key does not protect them.

This removes what cannot be read, the administrators included, in one step. Accounts and vaults stay, and the activity log names what was removed. **Two-factor sign-in is turned off for every user**, so tell them to turn it on again, and you enter the settings again in the panel. It makes a backup first and changes nothing when that fails. Before you run it, replace the value of `CONFIG_ENCRYPTION_KEY` in `.env` with the output of `openssl rand -hex 32`.

```bash
(
  set -eu
  cd ~/tildeck
  ./backup.sh
  docker compose stop server
  docker compose run --rm -T server python -m app.reset_administrators --encryption-key-lost
  docker compose up -d --wait
  docker compose logs --no-log-prefix server | grep 'setup token' | tail -n 1
)
```
