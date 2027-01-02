#!/usr/bin/env bash
#
# verify.sh - the single verification entry point. The same commands run on a
# developer machine and in CI.
#
#   scripts/verify.sh                  full run: every area
#   scripts/verify.sh --changed        only the areas changed against main (guards always run)
#   scripts/verify.sh --area <name>    one area: server | agent | panel | image | app | contract | guards,
#                                      or a part of app: app-code | app-apk | app-tests | app-tests-2-of-10
#   scripts/verify.sh --changed --print-areas   print the changed areas as JSON, run nothing (CI);
#                                      app is printed as the parts that run side by side
#
# Areas:
#   server    ruff, and pytest against a throwaway PostgreSQL, the oldest
#             supported version and the one in the Compose files; the relay
#             tests run the real agent and OpenSSH
#   agent     ruff, pytest, and the relay agent's image: non-root, and it
#             refuses to start without real settings
#   panel     panel lint, type checks, and the static build
#   image     the server runtime image (with the panel) builds and runs as non-root
#   app       app-code: Dart and Go format, flutter analyze, go vet
#             app-tests: tests with golden images, against throwaway servers
#             app-apk: release APK
#   contract  server/openapi.json and app/packages/tildeck_api match the server code
#   guards    text (locales, Hebrew, dashes), Compose, secrets, line endings,
#             file modes, the repository root, shellcheck, shfmt
#
# Everything runs in containers: the host needs Docker and nothing else. The
# test database is a throwaway PostgreSQL on a private network with a unique
# name, never the development database and never .env. Temporary containers,
# networks, and files are removed on exit, also on failure.

set -euo pipefail

# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
cd "$ROOT"

use_windows_worktree_in_wsl() {
  local git_dir
  [[ -f .git ]] || return 0
  command -v wslpath >/dev/null 2>&1 || return 0
  git_dir="$(sed -n 's/^gitdir: //p' .git)"
  [[ "$git_dir" =~ ^[A-Za-z]:[\\/] ]] || return 0
  GIT_DIR="$(wslpath -u "$git_dir")"
  GIT_WORK_TREE="$ROOT"
  export GIT_DIR GIT_WORK_TREE
}
use_windows_worktree_in_wsl

AREAS_ALL="server agent panel image app contract guards"
APP_PARTS="app-code app-apk app-tests"
APP_TEST_SHARDS=10
# Seconds on a GitHub runner, slowest first, so that the parts take the same
# time. A file that is not listed counts as APP_TEST_FILE_SECONDS.
APP_SLOW_TESTS="sessions_shell:160 mosh_integration:120 workspace_tabs:100 tab_strip:80 sftp_integration:70"
APP_TEST_FILE_SECONDS=6
APP_TEST_SHARD_PATTERN='^app-tests-([1-9][0-9]*)-of-([1-9][0-9]*)$'
RUN_ID="verify-$$-$(date +%s)"
NET="tildeck-$RUN_ID"
PG_CONTAINER="tildeck-$RUN_ID-db"
CONTRACT_DIR="out/$RUN_ID-contract"
SSH_NET="tildeck-$RUN_ID-ssh"
SSH_CONTAINER="tildeck-$RUN_ID-sshd"
TELNET_CONTAINER="tildeck-$RUN_ID-telnetd"
POSTGRES_CONTAINER="tildeck-$RUN_ID-postgres"
MYSQL_CONTAINER="tildeck-$RUN_ID-mysql"
MARIADB_CONTAINER="tildeck-$RUN_ID-mariadb"
MSSQL_CONTAINER="tildeck-$RUN_ID-mssql"
DATABASE_NET="tildeck-$RUN_ID-databases"
SERVER_TEST_IMAGE="tildeck-server:verify"
SERVER_RUNTIME_IMAGE="tildeck-server:verify-runtime"
AGENT_TEST_IMAGE="tildeck-agent:verify"
AGENT_RUNTIME_IMAGE="tildeck-agent:verify-runtime"
# The label on this run's key-file volume and the containers that use it,
# set once its random value exists, so cleanup finds only what this run made.
KEYS_LABEL=""

section() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

# Removes this run's labelled containers or volumes ($1: container or
# volume). Warns, naming the label, when Docker cannot list or remove them,
# so the test key volume is never left behind without a word.
remove_labelled() {
  local ids left
  local -a list=(docker container ls -aq) remove=(docker container rm -f -v)
  if [[ "$1" == volume ]]; then list=(docker volume ls -q) remove=(docker volume rm); fi
  if ! ids="$("${list[@]}" --filter "label=$KEYS_LABEL" 2>/dev/null)"; then
    warn "Could not list this run's test key ${1}s (label $KEYS_LABEL). Check: ${list[*]} --filter label=$KEYS_LABEL"
    return
  fi
  if [[ -n "$ids" ]]; then
    # shellcheck disable=SC2086 # one id per word
    "${remove[@]}" $ids >/dev/null 2>&1 || true
    if ! left="$("${list[@]}" --filter "label=$KEYS_LABEL" 2>/dev/null)" || [[ -n "$left" ]]; then
      warn "Could not remove this run's test key ${1}s (label $KEYS_LABEL). Remove them with: ${remove[*]} \$(${list[*]} --filter label=$KEYS_LABEL)"
    fi
  fi
}

cleanup() {
  # The labelled containers first (the key generator and the Flutter run of
  # an interrupted run): the networks and the key volume below cannot go
  # while a container still uses them.
  if [[ -n "$KEYS_LABEL" ]]; then remove_labelled container; fi
  # -v: the postgres image declares a data volume; without it every run
  # would leave an anonymous volume behind.
  docker rm -f -v "$PG_CONTAINER" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  # The agent first: it lives in the network of its server.
  relay_test_containers | sort | xargs docker rm -f -v >/dev/null 2>&1 || true
  docker rm -f -v "$SSH_CONTAINER" >/dev/null 2>&1 || true
  docker rm -f -v "$TELNET_CONTAINER" >/dev/null 2>&1 || true
  docker rm -f -v "$POSTGRES_CONTAINER" "$MYSQL_CONTAINER" "$MARIADB_CONTAINER" "$MSSQL_CONTAINER" >/dev/null 2>&1 || true
  docker network rm "$DATABASE_NET" >/dev/null 2>&1 || true
  docker network rm "$SSH_NET" >/dev/null 2>&1 || true
  if [[ -n "$KEYS_LABEL" ]]; then remove_labelled volume; fi
  rm -rf "${ROOT:?}/$CONTRACT_DIR"
}
trap cleanup EXIT

# --- Area selection ----------------------------------------------------------

changed_files() {
  local base
  if git rev-parse --verify -q origin/main >/dev/null; then
    base="$(git merge-base origin/main HEAD)"
  elif git rev-parse --verify -q main >/dev/null; then
    base="$(git merge-base main HEAD)"
  else
    warn "No main branch to compare against; running everything."
    printf 'VERIFY_ALL\n'
    return
  fi
  {
    git diff --name-only "$base" HEAD
    git diff --name-only HEAD
    git ls-files --others --exclude-standard
  } | sort -u
}

# The areas a list of changed paths touches. Shared tooling (this script, the
# script library, the toolchain pins, the CI workflows) touches every area.
areas_for() {
  local files="$1" areas="" shared='^(scripts/verify\.sh|scripts/lib/|scripts/toolchain/|\.github/(workflows|actions)/|VERIFY_ALL)'
  if grep -qE "^(server|agent)/|$shared" <<<"$files"; then areas+=" server"; fi
  if grep -qE "^agent/|$shared" <<<"$files"; then areas+=" agent"; fi
  if grep -qE "^panel/|$shared" <<<"$files"; then areas+=" panel"; fi
  if grep -qE "^(server/|panel/|VERSION$)|$shared" <<<"$files"; then areas+=" image"; fi
  if grep -qE "^(app/|agent/|server/.*(relay|team))|$shared" <<<"$files"; then areas+=" app"; fi
  if grep -qE "^(server/|app/packages/tildeck_api/)|$shared" <<<"$files"; then areas+=" contract"; fi
  printf '%s guards\n' "$areas"
}

is_area() {
  local name
  for name in $AREAS_ALL $APP_PARTS; do [[ "$1" == "$name" ]] && return 0; done
  [[ "$1" =~ $APP_TEST_SHARD_PATTERN ]] && ((BASH_REMATCH[1] <= BASH_REMATCH[2]))
}

parallel_areas() {
  local area shard
  for area in $1; do
    if [[ "$area" != app ]]; then
      printf '%s\n' "$area"
      continue
    fi
    printf '%s\n' app-code app-apk
    for ((shard = 1; shard <= APP_TEST_SHARDS; shard++)); do
      printf 'app-tests-%s-of-%s\n' "$shard" "$APP_TEST_SHARDS"
    done
  done
}

select_areas() {
  case "$1" in
    full) printf '%s\n' "$AREAS_ALL" ;;
    area)
      if ! is_area "$2"; then
        err "Unknown area: ${2:-<none>} (expected one of: $AREAS_ALL $APP_PARTS app-tests-<n>-of-<total>)"
        exit 2
      fi
      printf '%s\n' "$2"
      ;;
    changed) areas_for "$(changed_files)" ;;
  esac
}

# --- Areas -------------------------------------------------------------------

# Every step ends with "|| return 1": the area functions run inside an "if",
# where "set -e" is suspended, so a failing step would otherwise be masked by
# a later step that succeeds.

verify_server() {
  section "server: build the test image"
  docker build --build-context agent=./agent --target test -t "$SERVER_TEST_IMAGE" ./server || return 1

  section "server: ruff"
  docker run --rm "$SERVER_TEST_IMAGE" ruff check app tests || return 1
  docker run --rm "$SERVER_TEST_IMAGE" ruff format --check app tests || return 1

  server_tests postgres-oldest || return 1
  server_tests postgres || return 1
}

server_tests() {
  local image
  image="$(toolchain_image "$1")" || return 1
  section "server: pytest against a throwaway ${image%%@*}"
  # The database password and the settings encryption key are generated
  # for this run. They reach the containers through the environment of the
  # docker client, never on a command line.
  local pg_password test_key
  pg_password="$(random_hex 32)" || return 1
  test_key="$(random_hex 32)" || return 1
  docker network create "$NET" >/dev/null || return 1
  POSTGRES_PASSWORD="$pg_password" docker run -d --name "$PG_CONTAINER" --network "$NET" \
    -e POSTGRES_USER=tildeck -e POSTGRES_PASSWORD -e POSTGRES_DB=tildeck_test \
    "$image" >/dev/null || return 1
  local waited=0
  until docker exec "$PG_CONTAINER" pg_isready -U tildeck -d tildeck_test >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if ((waited >= 60)); then
      err "PostgreSQL did not become ready within 60s."
      docker logs "$PG_CONTAINER" >&2 || true
      return 1
    fi
  done
  TEST_DATABASE_URL="postgresql+asyncpg://tildeck:$pg_password@$PG_CONTAINER:5432/tildeck_test" \
    TEST_CONFIG_ENCRYPTION_KEY="$test_key" \
    docker run --rm --network "$NET" -e TEST_DATABASE_URL -e TEST_CONFIG_ENCRYPTION_KEY \
    "$SERVER_TEST_IMAGE" pytest -q || return 1
  docker rm -f -v "$PG_CONTAINER" >/dev/null || return 1
  docker network rm "$NET" >/dev/null || return 1
}

verify_agent() {
  section "agent: build the test image"
  docker build --target test -t "$AGENT_TEST_IMAGE" ./agent || return 1

  section "agent: ruff and pytest"
  docker run --rm "$AGENT_TEST_IMAGE" ruff check . || return 1
  docker run --rm "$AGENT_TEST_IMAGE" ruff format --check . || return 1
  docker run --rm "$AGENT_TEST_IMAGE" pytest -q || return 1

  section "agent: runtime image, non-root user and a health check"
  docker build --target runtime -t "$AGENT_RUNTIME_IMAGE" ./agent || return 1
  local uid health answer
  uid="$(docker run --rm "$AGENT_RUNTIME_IMAGE" id -u)" || return 1
  health="$(docker image inspect --format '{{if .Config.Healthcheck}}{{join .Config.Healthcheck.Test " "}}{{end}}' "$AGENT_RUNTIME_IMAGE")" || return 1
  if [[ "$uid" == 0 || "$health" != *"/tmp/connected"* ]]; then
    err "The relay agent's image runs as UID $uid with the health check '$health'."
    return 1
  fi

  section "agent: refuses the placeholder settings"
  if answer="$(docker run --rm --env-file agent/.env.example "$AGENT_RUNTIME_IMAGE" 2>&1)" \
    || [[ "$answer" != "Refusing to start: TILDECK_AGENT_TOKEN"* ]]; then
    err "The relay agent did not refuse the placeholder token: $answer"
    return 1
  fi
  log "agent image: UID $uid, health check, and no start with agent/.env.example"
}

verify_panel() {
  section "panel: lint and type checks"
  docker build --build-context panel=./panel -f server/Dockerfile --target panel-check ./server || return 1

  section "panel: static build"
  docker build --build-context panel=./panel -f server/Dockerfile --target panel-build \
    --build-arg "APP_VERSION=$(version)" ./server || return 1
}

verify_image() {
  section "image: server runtime image with the panel"
  docker build --build-context panel=./panel -f server/Dockerfile --target runtime \
    --build-arg "APP_VERSION=$(version)" -t "$SERVER_RUNTIME_IMAGE" ./server || return 1

  section "image: non-root runtime user and a real health check"
  local user uid health
  user="$(docker image inspect --format '{{.Config.User}}' "$SERVER_RUNTIME_IMAGE")" || return 1
  uid="$(docker run --rm --entrypoint id "$SERVER_RUNTIME_IMAGE" -u)" || return 1
  health="$(docker image inspect --format '{{if .Config.Healthcheck}}{{join .Config.Healthcheck.Test " "}}{{end}}' "$SERVER_RUNTIME_IMAGE")" || return 1
  if [[ -z "$user" || "$user" == root || "$uid" == 0 ]]; then
    err "The runtime image runs as root (USER '${user:-unset}', UID $uid)."
    return 1
  fi
  if [[ "$health" != *"/api/health/ready"* ]]; then
    err "The runtime image's health check does not call /api/health/ready: '$health'"
    return 1
  fi
  if ! docker run --rm --entrypoint test "$SERVER_RUNTIME_IMAGE" -f /app/panel/index.html; then
    err "The runtime image does not contain the built panel."
    return 1
  fi
  if ! docker run --rm --entrypoint sh "$SERVER_RUNTIME_IMAGE" -c 'rclone version && command -v ssh-keyscan' >/dev/null; then
    err "The runtime image cannot run rclone and ssh-keyscan, which the backups need."
    return 1
  fi
  log "runtime image: user $user (UID $uid), panel included, health check calls /api/health/ready"
}

install_stand_in_docker() {
  docker exec -i "$SSH_CONTAINER" sh -c 'cat > /usr/local/bin/docker && chmod 755 /usr/local/bin/docker' <<'FAKE'
#!/bin/sh
port=${SSH_CONNECTION#* }
state=/tmp/docker-${port%% *}
case $(cat "$state" 2>/dev/null) in
  denied) echo "permission denied while trying to connect to the docker API" >&2; exit 1 ;;
  off) echo "Cannot connect to the Docker daemon. Is the docker daemon running?" >&2; exit 1 ;;
  stuck) exec sleep 60 ;;
esac
web=8033c10e946f4f0c1d7be2a95836c0f1e2d3b4a5968778695a4b3c2d1e0f1234
plain=6558dc0d720b4f0c1d7be2a95836c0f1e2d3b4a5968778695a4b3c2d1e0f1234
db=b41c5a7d9e204f0c1d7be2a95836c0f1e2d3b4a5968778695a4b3c2d1e0f1234
name_of() ( case $1 in
  "$web") echo web ;;
  "$plain") echo plain ;;
  "$db") echo db ;;
  *) echo "Error response from daemon: No such container: $1" >&2; exit 1 ;;
esac )
status() { if [ -e "$state-$1-stopped" ]; then echo "Exited (0) 2 seconds ago"; else echo "Up 3 days"; fi; }
case $1 in
  ps)
    echo "$web|web|$(status web)|\"shop\"|\"web\"|\"1\"|\"nginx\"|\"80/tcp\""
    [ ! -e "$state-db" ] || echo "$db|db|$(status db)|\"shop\"|\"db\"|\"1\"|\"postgres:18\"|\"5432/tcp\""
    echo "$plain|plain|$(status plain)|\"\"|\"\"|\"\"|\"alpine\"|\"\"" ;;
  context) cat "$state-context" 2>/dev/null || echo unix:///var/run/docker.sock ;;
  inspect)
    name_of "$4" >/dev/null || exit
    cat "$state-db"
    [ ! -e "$state-db-fails" ] || { echo "template parsing error" >&2; exit 1; } ;;
  stats)
    echo "$web|50.00%|15.26MiB / 15.36GiB"
    echo "$plain|0.00%|424KiB / 15.36GiB" ;;
  info) echo 4 ;;
  stop) name=$(name_of "$2") || exit; touch "$state-$name-stopped" ;;
  start | restart) name=$(name_of "$2") || exit; rm -f "$state-$name-stopped" ;;
  logs) name_of "$5" >/dev/null || exit; while :; do echo "a line of the log"; sleep 1; done ;;
  exec) name=$(name_of "$3") || exit; shift 3; TILDECK_INSIDE=$name exec "$@" ;;
esac
FAKE
}

# A throwaway OpenSSH server for the client's SSH tests, with a password,
# a plain Ed25519 key, and a passphrase-protected one. Everything it holds is
# generated here for this run and removed with the container. The values
# reach the containers through the environment of the docker client, never
# on the docker command line.
start_test_sshd() {
  local password key_pass plain encrypted waited=0
  password="$(random_hex 18)" || return 1
  key_pass="$(random_hex 18)" || return 1
  docker network create "$SSH_NET" >/dev/null || return 1
  USER_PASSWORD="$password" docker run -d --name "$SSH_CONTAINER" --network "$SSH_NET" \
    -e PUID=1000 -e PGID=1000 -e USER_NAME=tildeck -e USER_PASSWORD -e PASSWORD_ACCESS=true \
    "$(toolchain_image openssh)" >/dev/null || return 1
  until docker exec "$SSH_CONTAINER" nc -z 127.0.0.1 2222 >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if ((waited >= 90)); then
      err "The test SSH server did not start within 90s."
      docker logs --tail 20 "$SSH_CONTAINER" >&2 || true
      return 1
    fi
  done
  # Keys are generated as the account's user, so authorized_keys has the
  # owner and mode sshd insists on.
  KEY_PASS="$key_pass" docker exec -u tildeck -e KEY_PASS "$SSH_CONTAINER" sh -c '
    ssh-keygen -q -t ed25519 -N "" -f /tmp/plain &&
    ssh-keygen -q -t ed25519 -N "$KEY_PASS" -f /tmp/encrypted &&
    ssh-keygen -q -t ed25519 -N "" -f /tmp/ca &&
    cat /tmp/plain.pub /tmp/encrypted.pub >> /config/.ssh/authorized_keys &&
    chmod 600 /config/.ssh/authorized_keys' || return 1
  # Accept the test's environment variables, allow port and agent
  # forwarding (the image turns it off; sshd keeps the first value of a
  # keyword, so these go first), trust certificates signed by the test
  # authority (/tmp/ca, which the account can sign with), and turn off the
  # penalties for failed sign-ins: the tests fail some on purpose, all from
  # one address, and would lock themselves out. A sign-in banner with a
  # color escape in it is shown before the shell, without the escape. Then
  # reload sshd (SIGHUP re-execs it with the new configuration) and wait
  # for it to listen again.
  docker exec "$SSH_CONTAINER" sh -c '
    printf "Tildeck test server\033[31m: authorized use only\n" > /tmp/banner &&
    sed -i -e "1i AllowAgentForwarding yes" -e "1i AllowTcpForwarding yes" \
      -e "1i TrustedUserCAKeys /tmp/ca.pub" -e "1i PerSourcePenalties no" \
      -e "1i Banner /tmp/banner" /config/sshd/sshd_config &&
    echo "AcceptEnv TILDECK_*" >> /config/sshd/sshd_config &&
    pkill -HUP -f "sshd.pam -D"' || return 1
  waited=0
  sleep 1
  until docker exec "$SSH_CONTAINER" nc -z 127.0.0.1 2222 >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if ((waited >= 30)); then
      err "The test SSH server did not come back after its reload."
      return 1
    fi
  done
  if ! docker exec "$SSH_CONTAINER" sh -c \
    'apk add --no-cache --quiet mosh-server >/dev/null && mosh-server --version 2>&1 | grep -q "mosh 1\.4\."'; then
    err "Could not install mosh-server 1.4 from the Alpine mirrors on the test SSH server."
    return 1
  fi
  install_stand_in_docker || return 1
  plain="$(docker exec "$SSH_CONTAINER" cat /tmp/plain)" || return 1
  encrypted="$(docker exec "$SSH_CONTAINER" cat /tmp/encrypted)" || return 1
  if [[ "$plain" != *"-----END OPENSSH PRIVATE KEY-----" || "$encrypted" != *"-----END OPENSSH PRIVATE KEY-----" ]]; then
    err "The test SSH server's keys could not be read back whole."
    return 1
  fi
  export TILDECK_TEST_SSH_PASSWORD="$password" TILDECK_TEST_SSH_KEY="$plain" \
    TILDECK_TEST_SSH_KEY_ENCRYPTED="$encrypted" TILDECK_TEST_SSH_KEY_PASSPHRASE="$key_pass"
  # This sets the Flutter options; the steps after it only add to them.
  FLUTTER_DOCKER_ARGS=(
    --network "$SSH_NET"
    -e TILDECK_REQUIRE_SSH_TESTS=1
    -e "TILDECK_TEST_SSH_HOST=$SSH_CONTAINER"
    -e TILDECK_TEST_SSH_PORT=2222
    -e TILDECK_TEST_SSH_USER=tildeck
    -e TILDECK_TEST_SSH_PASSWORD
    -e TILDECK_TEST_SSH_KEY
    -e TILDECK_TEST_SSH_KEY_ENCRYPTED
    -e TILDECK_TEST_SSH_KEY_PASSPHRASE
    -e "TILDECK_TEST_MOSH_HOST=$SSH_CONTAINER"
  )
  start_test_relay
}

# A throwaway Telnet server on the same network: BusyBox telnetd, which
# gives a shell without signing in. Only the Telnet tests talk to it.
start_test_telnetd() {
  local waited=0
  docker run -d --name "$TELNET_CONTAINER" --network "$SSH_NET" \
    "$(toolchain_image telnet)" telnetd -F -p 2323 -l /bin/sh >/dev/null || return 1
  until docker exec "$TELNET_CONTAINER" nc -z 127.0.0.1 2323 >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if ((waited >= 30)); then
      err "The test Telnet server did not start within 30s."
      return 1
    fi
  done
  FLUTTER_DOCKER_ARGS+=(-e "TILDECK_TEST_TELNET_HOST=$TELNET_CONTAINER" -e TILDECK_TEST_TELNET_PORT=2323)
}

start_test_databases() {
  local password name
  password="A$(random_hex 18)" || return 1
  docker network create "$DATABASE_NET" >/dev/null || return 1
  POSTGRES_PASSWORD="$password" docker run -d --name "$POSTGRES_CONTAINER" --network "$DATABASE_NET" \
    -e POSTGRES_PASSWORD "$(toolchain_image postgres)" >/dev/null || return 1
  for name in "$MYSQL_CONTAINER" "$MARIADB_CONTAINER"; do
    MYSQL_ROOT_PASSWORD="$password" docker run -d --name "$name" --network "$DATABASE_NET" \
      -e MYSQL_ROOT_PASSWORD "$(toolchain_image "${name##*-}")" >/dev/null || return 1
  done
  MSSQL_SA_PASSWORD="$password" SQLCMDPASSWORD="$password" docker run -d --name "$MSSQL_CONTAINER" \
    --network "$DATABASE_NET" --memory 3g -e ACCEPT_EULA=Y -e MSSQL_PID=Developer -e MSSQL_SA_PASSWORD \
    -e SQLCMDPASSWORD "$(toolchain_image mssql)" >/dev/null || return 1
  export TILDECK_TEST_DATABASE_PASSWORD="$password"
}

connect_test_databases() {
  local address_once_set_up=127.0.0.1
  local -a sqlcmd=(/opt/mssql-tools18/bin/sqlcmd -C -b -l 2 -U sa -Q "SELECT 1")
  docker network connect "$DATABASE_NET" "$SSH_CONTAINER" || return 1
  wait_for_database "$POSTGRES_CONTAINER" pg_isready -U postgres -h "$address_once_set_up" || return 1
  wait_for_database "$MYSQL_CONTAINER" mysqladmin ping -h "$address_once_set_up" || return 1
  wait_for_database "$MARIADB_CONTAINER" mariadb-admin ping -h "$address_once_set_up" || return 1
  wait_for_database "$MSSQL_CONTAINER" "${sqlcmd[@]}" -S "$address_once_set_up" || return 1
  FLUTTER_DOCKER_ARGS+=(
    -e "TILDECK_TEST_POSTGRES_HOST=$POSTGRES_CONTAINER"
    -e "TILDECK_TEST_MYSQL_HOST=$MYSQL_CONTAINER"
    -e "TILDECK_TEST_MARIADB_HOST=$MARIADB_CONTAINER"
    -e "TILDECK_TEST_MSSQL_HOST=$MSSQL_CONTAINER"
    -e TILDECK_TEST_DATABASE_PASSWORD
  )
}

wait_for_database() {
  local container="$1" waited=0
  shift
  until docker exec "$container" "$@" >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if ((waited >= 120)); then
      err "The test database $container did not become ready within 120s."
      docker logs --tail 20 "$container" >&2 || true
      return 1
    fi
  done
}

# Writes the key files the client's import tests read, made by puttygen for
# this run, so the tests never check the client's own output against itself:
# a PuTTY key file for each format the client reads (versions 2 and 3, plain
# or encrypted, each Argon2 variant, RSA, DSA, ECDSA, Ed25519) with
# puttygen's fingerprint of it, and a passphrase-protected OpenSSH key. The
# Argon2 settings are fixed, so the cost does not depend on the machine.
# Its first argument is the directory to write to, inside the generator
# container. The passphrase comes in TILDECK_TEST_KEY_PASSPHRASE.
# shellcheck disable=SC2016
KEYGEN_SCRIPT='
set -eu
umask 077
export DEBIAN_FRONTEND=noninteractive
if ! apt-get update -qq --error-on=any >/dev/null \
  || ! apt-get install -y -qq --no-install-recommends putty-tools >/dev/null; then
  echo "Could not install putty-tools from the Debian mirrors." >&2
  exit 1
fi
if ! puttygen --version | grep -qx "puttygen: Release 0.83"; then
  echo "Expected puttygen 0.83, found: $(puttygen --version | head -n 1)" >&2
  exit 1
fi
cd "$1"
printf "%s" "$TILDECK_TEST_KEY_PASSPHRASE" >/tmp/passphrase
: >/tmp/none
argon="memory=8192,passes=21,parallelism=1"
key() { # name, type, bits (or -), passphrase file, PPK parameters
  if [ "$3" = - ]; then set -- "$1" "$2" "" "$4" "$5"; fi
  puttygen -q -t "$2" ${3:+-b "$3"} -C "$1" --new-passphrase "$4" --ppk-param "$5" -o "$1.ppk"
  # Not in a pipeline: sh would take the status of the last command only.
  fingerprint="$(puttygen -l -E sha256 "$1.ppk")"
  printf "%s\n" "$fingerprint" | cut -d " " -f 1-3 >"$1.fp"
}
key ed25519-v3-plain ed25519 - /tmp/none version=3
key ed25519-v3-argon2id ed25519 - /tmp/passphrase "version=3,kdf=argon2id,$argon"
key ecdsa256-v3-plain ecdsa 256 /tmp/none version=3
key ecdsa384-v3-argon2d ecdsa 384 /tmp/passphrase "version=3,kdf=argon2d,$argon"
key rsa-v3-argon2i rsa 2048 /tmp/passphrase "version=3,kdf=argon2i,$argon"
key rsa-v2-encrypted rsa 2048 /tmp/passphrase version=2
key ed25519-v2-plain ed25519 - /tmp/none version=2
key ecdsa521-v2-plain ecdsa 521 /tmp/none version=2
key dsa-v3-plain dsa 1024 /tmp/none version=3
key openssh-ed25519 ed25519 - /tmp/passphrase version=3
puttygen openssh-ed25519.ppk --old-passphrase /tmp/passphrase --new-passphrase /tmp/passphrase \
  -O private-openssh-new -o openssh-ed25519-encrypted
rm openssh-ed25519.ppk
mv openssh-ed25519.fp openssh-ed25519-encrypted.fp
for f in *.ppk *.fp openssh-ed25519-encrypted; do test -s "$f"; done
'

make_test_key_files() {
  local run_label passphrase volume
  run_label="$(random_hex 16)" || return 1
  passphrase="$(random_hex 24)" || return 1
  KEYS_LABEL="tildeck.verify-run=$run_label"
  volume="$(docker volume create --label "$KEYS_LABEL")" || return 1
  if ! TILDECK_TEST_KEY_PASSPHRASE="$passphrase" docker run --rm --label "$KEYS_LABEL" \
    -e TILDECK_TEST_KEY_PASSPHRASE -v "$volume:/keys" \
    "$(toolchain_image keygen)" sh -c "$KEYGEN_SCRIPT" keygen /keys; then
    err "The test key files could not be made."
    return 1
  fi
  export TILDECK_TEST_KEY_PASSPHRASE="$passphrase"
  FLUTTER_DOCKER_ARGS+=(
    --label "$KEYS_LABEL"
    -v "$volume:/keys:ro"
    -e TILDECK_REQUIRE_KEY_FILE_TESTS=1
    -e TILDECK_TEST_KEY_FILES=/keys
    -e TILDECK_TEST_KEY_PASSPHRASE
  )
}

verify_app() {
  verify_app_code && verify_app_tests && verify_app_apk
}

verify_app_code() {
  section "app: format and analyze"
  # shellcheck disable=SC2016
  flutter_run '
    echo "-- flutter pub get (the committed pubspec.lock must be current)"
    flutter pub get --enforce-lockfile
    echo "-- dart format"
    dart format --output none --set-exit-if-changed $(find lib test packages/tildeck_mssql -name "*.dart" ! -name "app_localizations*")
    echo "-- gofmt and go vet"
    test -z "$(gofmt -l packages/tildeck_mssql/go)"
    (cd packages/tildeck_mssql/go && go vet .)
    echo "-- flutter analyze"
    flutter analyze
  '
}

app_test_files() {
  (cd app && find test -name '*_test.dart') | LC_ALL=C sort \
    | awk -v shard="$1" -v shards="$2" -v slow="$APP_SLOW_TESTS" -v usual="$APP_TEST_FILE_SECONDS" '
      function give(file, seconds, part, least) {
        least = 1
        for (part = 2; part <= shards; part++) if (load[part] < load[least]) least = part
        load[least] += seconds
        if (least == shard) printf "%s ", file
      }
      { files[NR] = $0; found[$0] = 1 }
      END {
        count = split(slow, entries, " ")
        for (i = 1; i <= count; i++) {
          split(entries[i], entry, ":")
          file = "test/" entry[1] "_test.dart"
          if (file in found) { give(file, entry[2]); delete found[file] }
        }
        for (i = 1; i <= NR; i++) if (files[i] in found) give(files[i], usual)
      }'
}

verify_app_tests() {
  local shard="${1:-1}" shards="${2:-1}" files flutter_pull
  files="$(app_test_files "$shard" "$shards")" || return 1
  if [[ -z "$files" ]]; then
    err "No test files for part $shard of $shards."
    return 1
  fi

  section "app: container images for the tests"
  pull_toolchain_images flutter golang &
  flutter_pull=$!
  pull_toolchain_images openssh telnet postgres mysql mariadb mssql keygen || return 1

  section "app: throwaway OpenSSH (with mosh-server), relay, Telnet, and database servers for the connection tests"
  start_test_databases || return 1
  start_test_sshd || return 1
  start_test_telnetd || return 1
  connect_test_databases || return 1

  section "app: one-time key files for the key import tests"
  make_test_key_files || return 1

  section "app: tests and golden images, part $shard of $shards"
  wait "$flutter_pull" || return 1
  flutter_run "
    flutter pub get --enforce-lockfile
    flutter test $files
  " || return 1
  FLUTTER_DOCKER_ARGS=()
  unset TILDECK_TEST_SSH_PASSWORD TILDECK_TEST_SSH_KEY TILDECK_TEST_SSH_KEY_ENCRYPTED \
    TILDECK_TEST_SSH_KEY_PASSPHRASE TILDECK_TEST_KEY_PASSPHRASE TILDECK_TEST_RELAY_TOKEN \
    TILDECK_TEST_TEAM_INVITES TILDECK_TEST_DATABASE_PASSWORD
}

verify_app_apk() {
  section "app: release APK"
  flutter_run '
    flutter pub get --enforce-lockfile
    flutter build apk --release --build-name='"$(version)"'
  '
}

verify_contract() {
  section "contract: server/openapi.json matches the server code"
  local spec
  spec="$(export_openapi)" || return 1
  if ! diff -u server/openapi.json <(printf '%s\n' "$spec"); then
    err "server/openapi.json is out of date. Run: scripts/local.sh contract"
    return 1
  fi
  log "server/openapi.json is current"

  section "contract: the generated Dart client matches server/openapi.json"
  generate_api_client server/openapi.json "$CONTRACT_DIR/tildeck_api" || return 1
  if ! diff -r -x pubspec.lock -x .dart_tool app/packages/tildeck_api "$CONTRACT_DIR/tildeck_api"; then
    err "app/packages/tildeck_api is out of date or edited by hand. Run: scripts/local.sh contract"
    return 1
  fi
  log "app/packages/tildeck_api is current"
}

# Tracked lines that give the bootstrap secrets a fixed value: a URL with
# an inline password, or POSTGRES_PASSWORD / CONFIG_ENCRYPTION_KEY set to a
# literal (shell and env files: NAME=value and NAME='value'; YAML:
# NAME: value; any file: ["NAME"] = "value" and ("NAME", "value")). The
# change-me placeholder and
# $ references are allowed. Prints path:line only, never the matched text,
# so a found secret does not land in a log. Fails when the search itself
# fails. A focused regression guard for these values, not a general secret
# scanner. It errs on the strict side: a quoted list of setting names on one
# line also matches; write such a list one name per line.
fixed_secret_lines() {
  local q="[\"']" names="(POSTGRES_PASSWORD|CONFIG_ENCRYPTION_KEY|TILDECK_AGENT_TOKEN)" found="" part status i
  # Each value match ends with the character after the value (or the end of
  # the line), so the check below sees whether a placeholder stands alone.
  local term="([\"'[:space:],)\$/]|\$)"
  local -a searches=(
    '[a-z][a-z0-9+.-]*://[^/:@[:space:]"'"'"']+:[^@[:space:]/"'"'"']+@'
    "$names=${q}?[^[:space:]\"'\$/]+$term"
    "$names${q}\]?[[:space:]]*(=|,)[[:space:]]*${q}[^[:space:]\"'\$]+$term"
    "$names:[[:space:]]+${q}?[^\"'\$]+([\"']|\$)"
    "$names='[^']*'"
  )
  local -a where=(
    ". :!app/packages/tildeck_api"
    ". :!app/packages/tildeck_api :!*.py"
    ". :!app/packages/tildeck_api"
    "*.yml *.yaml"
    ". :!app/packages/tildeck_api :!*.py"
  )
  # What is allowed, judged on the whole value: a URL password that is
  # exactly change-me or a $ reference; any other value that is exactly
  # change-me, quoted or ending the word (the other patterns never match a
  # $ reference).
  local placeholder="[=,:][[:space:]]*(${q}change-me${q}|change-me([[:space:]]|\$))\$"
  local -a allowed=(
    '://[^/:@[:space:]"'"'"']+:(change-me|\$[^@]*)@$'
    "$placeholder"
    "$placeholder"
    ":[[:space:]]+(${q}change-me${q}|change-me[[:space:]]*)\$"
    "='change-me'\$"
  )
  local -a specs
  for i in 0 1 2 3 4; do
    status=0
    # Split into pathspecs without glob expansion by the shell.
    read -ra specs <<<"${where[i]}"
    part="$(git grep -nIoE -e "${searches[i]}" -- "${specs[@]}")" || status=$?
    if ((status > 1)); then return 1; fi
    if [[ -n "$part" ]]; then
      found+="$(grep -vE "${allowed[i]}" <<<"$part" || true)"$'\n'
    fi
  done
  grep -v '^$' <<<"$found" | cut -d: -f1,2 | sort -u || true
}

# Tracked files that hold a private key: a line that starts a PuTTY key
# file or a PEM private key block, in the working tree or in the index
# (what the next commit holds). Prints paths only. Fails when a search
# itself fails.
private_key_files() {
  local pattern='^(PuTTY-User-Key-File-[0-9]+: |-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY-----)'
  local found="" part status where
  for where in worktree index; do
    status=0
    if [[ "$where" == index ]]; then
      part="$(git grep -lIE --cached -e "$pattern")" || status=$?
    else
      part="$(git grep -lIE -e "$pattern")" || status=$?
    fi
    if ((status > 1)); then return 1; fi
    found+="$part"$'\n'
  done
  grep -v '^$' <<<"$found" | sort -u || true
}

# The files allowed at the repository root (docs/project-foundation.md,
# "Planned repository root").
ROOT_FILES=".env.example .gitattributes .gitignore AGENTS.md CHANGELOG.md LICENSE README.md VERSION docker-compose.yml"

verify_guards() {
  local ok=0 f

  section "guards: locales, Hebrew, and Unicode dashes"
  git ls-files -z | docker run --rm -i -v "$ROOT:/repo:ro" -w /repo "$(toolchain_image python)" \
    python3 scripts/check-text.py --stdin || ok=1

  section "guards: no build: in Compose files"
  local compose_files=(docker-compose.yml agent/docker-compose.yml docs/development/docker-compose-dev.example.yml)
  [[ -f docker-compose-dev.yml ]] && compose_files+=(docker-compose-dev.yml)
  if grep -nE '^\s*build:' "${compose_files[@]}"; then
    err "Compose files must not build images. The scripts and the publish workflow build them."
    ok=1
  else
    log "no build: in ${compose_files[*]}"
  fi

  section "guards: nothing machine-local or secret is tracked"
  for f in .env agent/.env docker-compose-dev.yml; do
    if git ls-files --error-unmatch "$f" >/dev/null 2>&1; then
      err "$f is tracked by Git. Remove it from the index."
      ok=1
    fi
  done
  if git ls-files | grep -E '\.(jks|keystore)$|(^|/)key\.properties$'; then
    err "Signing material is tracked by Git."
    ok=1
  fi

  section "guards: no fixed bootstrap secrets in tracked files"
  local secret_hits
  if ! secret_hits="$(fixed_secret_lines)"; then
    err "The search for fixed secrets failed."
    ok=1
  elif [[ -n "$secret_hits" ]]; then
    err "A fixed password, key, or database URL with a password is tracked (generate it per run instead):"
    printf '%s\n' "$secret_hits" >&2
    ok=1
  else
    log "no fixed database passwords, encryption keys, or URLs with passwords"
  fi

  section "guards: no private keys in tracked files"
  local key_files
  if ! key_files="$(private_key_files)"; then
    err "The search for private keys failed."
    ok=1
  elif [[ -n "$key_files" ]]; then
    err "A private key is tracked (tests generate their keys per run instead):"
    printf '%s\n' "$key_files" >&2
    ok=1
  else
    log "no PuTTY or PEM private keys"
  fi

  section "guards: the repository root holds only the listed files"
  local extra
  extra="$(git ls-files | grep -v / | grep -vxF -f <(tr ' ' '\n' <<<"$ROOT_FILES") || true)"
  if [[ -n "$extra" ]]; then
    err "Unlisted files at the repository root (add them to the plan or move them): $extra"
    ok=1
  fi

  section "guards: line endings"
  local crlf=0
  while IFS= read -r f; do
    if grep -q $'\r' "$f"; then
      err "CRLF line ending in $f"
      crlf=1
    fi
  done < <(git ls-files -- '*.sh' '*.py' '*Dockerfile' '*.yml' '*.yaml')
  if ((crlf == 0)); then log "scripts, Dockerfiles, and YAML files are LF"; else ok=1; fi

  section "guards: workflow scripts are executable"
  while read -r mode f; do
    if [[ "$mode" != 100755 ]]; then
      err "$f is not executable in Git (fix: git update-index --chmod=+x $f)"
      ok=1
    fi
  done < <(git ls-files -s -- ':(glob)scripts/*.sh' ':(glob)scripts/*.py' | awk '{ print $1, $4 }')

  section "guards: GitHub Actions workflows"
  if [[ -d .github/workflows ]]; then
    docker run --rm -v "$ROOT:/repo:ro" -w /repo "$(toolchain_image actionlint)" -color || ok=1
  fi

  section "guards: shellcheck and shfmt"
  # Paths are resolved here and passed one by one: a glob would expand on
  # the host, not in the container.
  local sh_files=()
  while IFS= read -r f; do sh_files+=("/repo/$f"); done < <(git ls-files -- 'scripts/*.sh')
  docker run --rm -v "$ROOT:/repo:ro" -w /repo "$(toolchain_image shellcheck)" -x -S style "${sh_files[@]}" || ok=1
  if ! docker run --rm -v "$ROOT:/repo:ro" "$(toolchain_image shfmt)" -d -i 2 -ci -bn "${sh_files[@]}"; then
    err "shfmt found formatting differences. Fix: docker run --rm -v \"\$PWD:/repo\" $(toolchain_image shfmt) -w -i 2 -ci -bn /repo/scripts"
    ok=1
  fi

  return "$ok"
}

# --- Main --------------------------------------------------------------------

MODE="full"
AREA=""
PRINT_ONLY=false
while (($# > 0)); do
  case "$1" in
    --changed) MODE="changed" ;;
    --print-areas) PRINT_ONLY=true ;;
    --area)
      MODE="area"
      AREA="${2:-}"
      shift
      ;;
    -h | --help)
      sed -n '3,31p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      err "Unknown argument: $1"
      exit 2
      ;;
  esac
  shift
done

AREAS="$(select_areas "$MODE" "$AREA")"

# CI asks which areas a change touches, so the path-to-area mapping lives
# only here. Printed as a JSON array for a job matrix; nothing runs.
if [[ "$PRINT_ONLY" == true ]]; then
  parallel_areas "$AREAS" | awk 'BEGIN { printf "[" } { printf "%s\"%s\"", (NR > 1 ? "," : ""), $0 } END { print "]" }'
  exit 0
fi

log "verify: mode=$MODE areas=[${AREAS# }]"

PASSED=()
FAILED=()
SKIPPED=()
verify_area() {
  if [[ "$1" =~ $APP_TEST_SHARD_PATTERN ]]; then
    verify_app_tests "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  else
    "verify_${1//-/_}"
  fi
}
for area in $AREAS; do
  if verify_area "$area"; then PASSED+=("$area"); else FAILED+=("$area"); fi
done
for area in $AREAS_ALL; do
  grep -qE "(^| )$area(-| |\$)" <<<"$AREAS" || SKIPPED+=("$area")
done

section "summary"
if ((${#PASSED[@]} > 0)); then log "passed:  ${PASSED[*]}"; fi
if ((${#SKIPPED[@]} > 0)); then warn "skipped: ${SKIPPED[*]}"; fi
if ((${#FAILED[@]} > 0)); then
  err "FAILED:  ${FAILED[*]}"
  exit 1
fi
log "verify passed"
