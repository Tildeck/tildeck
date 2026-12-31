# shellcheck shell=bash
# Variables defined here are used by the scripts that source this file.
# shellcheck disable=SC2034
#
# Shared by the workflow scripts: sourced, never run. Sets ROOT to the
# repository root and provides logging, the pinned toolchain images, and the
# steps more than one script needs (Flutter in a container, the API contract).

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

log() { printf '\033[36m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
err() { printf '\033[31m%s\033[0m\n' "$*" >&2; }

# The development stack (scripts/local.sh, scripts/try-pr.sh). The Compose
# file is machine-local and never falls back to the production file.
DEV_COMPOSE_FILE="docker-compose-dev.yml"
DEV_COMPOSE_TEMPLATE="docs/development/docker-compose-dev.example.yml"
DEV_ENV_FILE=".env"
DEV_PROJECT="tildeck-dev"
DEV_SERVER_IMAGE="tildeck-server:dev"
DEV_SERVER_CONTAINER="tildeck-server-dev"
DEV_DB_CONTAINER="tildeck-postgres-dev"
DEV_DB_VOLUME="tildeck-db-data"
DEV_URL="http://localhost:8280"

require_dev_compose_file() {
  if [[ ! -f "$ROOT/$DEV_COMPOSE_FILE" ]]; then
    err "$DEV_COMPOSE_FILE is missing. It is machine-local; create it from the template:"
    err "  cp $DEV_COMPOSE_TEMPLATE $DEV_COMPOSE_FILE"
    exit 1
  fi
}

require_dev_stack() {
  require_dev_compose_file
  if [[ ! -f "$ROOT/$DEV_ENV_FILE" ]]; then
    err "$DEV_ENV_FILE is missing. scripts/local.sh up creates it with generated secrets."
    err "Every checkout on this machine shares one development stack: if it already exists,"
    err "copy the $DEV_ENV_FILE of the checkout that created it."
    exit 1
  fi
}

# Whether the development database volume exists. docker volume ls fails
# when Docker cannot answer, and then this exits: an error is never taken
# for a missing volume.
dev_db_volume_exists() {
  local found
  if ! found="$(docker volume ls -q --filter "name=^${DEV_DB_VOLUME}\$")"; then
    err "Docker did not answer whether $DEV_DB_VOLUME exists. Stopped here."
    exit 1
  fi
  [[ -n "$found" ]]
}

# The ignored .env of the development stack, created once with generated
# secrets (scripts/local.sh up). An existing file is never overwritten.
ensure_dev_env() {
  local env="$ROOT/$DEV_ENV_FILE" password key
  if [[ -L "$env" || (-e "$env" && ! -f "$env") ]]; then
    err "$DEV_ENV_FILE is not a regular file. Move it away and run this again."
    exit 1
  fi
  [[ -f "$env" ]] && return 0

  if dev_db_volume_exists; then
    err "$DEV_ENV_FILE is missing, but the development database ($DEV_DB_VOLUME) exists."
    err "It was set up with another $DEV_ENV_FILE: copy that file here, from the checkout that created it."
    err "Or delete the development data, which cannot be undone:"
    err "  docker rm -f $DEV_SERVER_CONTAINER $DEV_DB_CONTAINER && docker volume rm $DEV_DB_VOLUME"
    exit 1
  fi

  log "Creating $DEV_ENV_FILE with generated secrets ..."
  # Written completely into a file inside a private temporary directory,
  # then published with a hard link, which fails instead of replacing an
  # existing file. The directory is made owner-only first, so the file is
  # owner-only from the moment it exists (an access granted when a file is
  # opened stays with that handle, so tightening it later is not enough).
  # The trap removes the directory on any exit, also an interrupted one.
  local tmp_file
  DEV_ENV_TMP="$(mktemp -d "$env.new.XXXXXX")" || exit 1
  trap 'rm -rf -- "$DEV_ENV_TMP"' EXIT
  trap 'exit 130' INT TERM HUP
  ensure_owner_only "$DEV_ENV_TMP" dir || exit 1
  tmp_file="$DEV_ENV_TMP/env"
  (umask 077 && : >"$tmp_file") || exit 1
  ensure_owner_only "$tmp_file" || exit 1
  password="$(random_hex 32)" || exit 1
  key="$(random_hex 32)" || exit 1
  {
    printf '# Created by scripts/local.sh with generated secrets. Never commit it.\n'
    # The values reach awk through its environment, not its command line.
    PASSWORD="$password" KEY="$key" awk '
      /^POSTGRES_PASSWORD=/ { print "POSTGRES_PASSWORD=" ENVIRON["PASSWORD"]; next }
      /^DATABASE_URL=/ { sub(/:change-me@/, ":" ENVIRON["PASSWORD"] "@"); print; next }
      /^CONFIG_ENCRYPTION_KEY=/ { print "CONFIG_ENCRYPTION_KEY=" ENVIRON["KEY"]; next }
      { print }
    ' "$ROOT/.env.example"
  } >>"$tmp_file" || exit 1
  if grep -E '^(POSTGRES_PASSWORD|DATABASE_URL|CONFIG_ENCRYPTION_KEY)=' "$tmp_file" | grep -q 'change-me' \
    || (($(grep -cE '^(POSTGRES_PASSWORD|DATABASE_URL|CONFIG_ENCRYPTION_KEY)=' "$tmp_file") != 3)); then
    err ".env.example no longer has the expected POSTGRES_PASSWORD, DATABASE_URL, and CONFIG_ENCRYPTION_KEY lines."
    exit 1
  fi
  if ! ln -T -- "$tmp_file" "$env"; then
    err "$DEV_ENV_FILE appeared while it was being created. Nothing was overwritten."
    exit 1
  fi
  rm -rf -- "$DEV_ENV_TMP"
  trap - EXIT INT TERM HUP
  log "Created $DEV_ENV_FILE. Keep it: the development database needs these values."
}

# The current Windows user's SID and a file's owner and access list (SDDL),
# separated by a space. The path reaches PowerShell through WSLENV, which
# translates it, not through the command string. stdin is closed: started
# from WSL with an inherited stdin, PowerShell can print nothing.
# shellcheck disable=SC2016 # the command is PowerShell code, expanded there
windows_acl() {
  TILDECK_ACL_PATH="$1" WSLENV="TILDECK_ACL_PATH/p${WSLENV:+:$WSLENV}" powershell.exe -NoProfile -NonInteractive -Command \
    '$p = $env:TILDECK_ACL_PATH; $acl = if ([System.IO.Directory]::Exists($p)) { [System.IO.Directory]::GetAccessControl($p) } else { [System.IO.File]::GetAccessControl($p) }; [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value + " " + $acl.GetSecurityDescriptorSddlForm([System.Security.AccessControl.AccessControlSections]"Owner, Access")' \
    </dev/null 2>/dev/null | tr -d '\r'
}

# True when the SDDL says: owned by the SID, inheritance off, and one entry,
# full control for the SID. $1: "SID SDDL" from windows_acl.
# $2: "dir" for a directory, whose one entry is inherited by the files
# created in it (OICI).
windows_owner_only() {
  local sid="${1%% *}" sddl="${1#* }" flags="" want
  [[ "${2:-}" == dir ]] && flags="OICI"
  want="^O:${sid}D:P[A-Z]*\\(A;${flags};FA;;;${sid}\\)\$"
  [[ -n "$sid" && "$sddl" =~ $want ]]
}

# Make a file readable by its owner only, and verify it. On a Windows drive
# under WSL, chmod has no effect and the Windows access list decides; it is
# tightened in one icacls command (never widened on the way) and checked.
# $2: "dir" for a directory (mode 700; on Windows, an entry its new files
# inherit).
ensure_owner_only() {
  local file="$1" kind="${2:-file}" win="" state sid grant="F" mode=600
  if [[ "$kind" == dir ]]; then grant="(OI)(CI)F" mode=700; fi
  # A Windows drive gives C:\...; a WSL path gives \\wsl.localhost\...
  if command -v wslpath >/dev/null 2>&1; then
    win="$(wslpath -w "$file" 2>/dev/null)" || win=""
  fi
  # Windows drives are mounted as 9p (v9fs). There, mode 600 can sit beside
  # a Windows access list that lets other accounts read the file, so only
  # the access list counts; when it cannot be checked, refuse.
  if [[ "$win" =~ ^[A-Za-z]: || "$(stat -f -c %T "$file" 2>/dev/null)" == v9fs ]]; then
    if [[ ! "$win" =~ ^[A-Za-z]: ]]; then
      err "$file is on a Windows drive, but its Windows permissions cannot be checked."
      return 1
    fi
    state="$(windows_acl "$file")"
    windows_owner_only "$state" "$kind" && return 0
    sid="${state%% *}"
    if [[ -z "$sid" || "${state#* }" != "O:${sid}D:"* ]]; then
      err "$file must belong to your Windows account, and its permissions could not be checked."
      return 1
    fi
    icacls.exe "$win" /inheritance:r /grant:r "*$sid:$grant" </dev/null >/dev/null 2>&1 || true
    windows_owner_only "$(windows_acl "$file")" "$kind" && return 0
    err "$file must be readable only by you. Remove the other accounts' access to it (Properties, Security) and run this again."
    return 1
  fi
  chmod "$mode" "$file" 2>/dev/null || true
  if [[ "$(stat -c '%a %u' "$file" 2>/dev/null)" != "$mode $(id -u)" ]]; then
    err "$file must be yours and readable only by you (mode $mode), and could not be made so."
    return 1
  fi
}

# Refuse to start the development stack unless the values Compose resolves
# (from .env, or exported in this shell) are present, generated, and agree.
# The check runs in the server's dependency image with this checkout's code
# (app/dev_env_check.py) and prints names, never values; Compose's own error
# output, which can quote a .env line, is not shown.
#
# Known limits: the files are read again when the stack starts, so a change
# to .env between this check and the start is not seen; and a checkout
# whose .env differs from the one that set up the shared database passes
# this check but its server cannot sign in to PostgreSQL (copy the right
# .env and start again; no data is written or lost).
require_dev_secrets() {
  local env="$ROOT/$DEV_ENV_FILE" config image
  if [[ -L "$env" || ! -f "$env" ]]; then
    err "$DEV_ENV_FILE is missing or not a regular file."
    exit 1
  fi
  ensure_owner_only "$env" || exit 1
  if ! config="$(dev_compose config --format json 2>/dev/null)"; then
    err "docker compose could not read $DEV_COMPOSE_FILE or $DEV_ENV_FILE. Check the syntax of both, and that"
    err "$DEV_ENV_FILE sets POSTGRES_DB, POSTGRES_USER, POSTGRES_PASSWORD, DATABASE_URL, and CONFIG_ENCRYPTION_KEY."
    exit 1
  fi
  if ! image="$(server_deps_image)"; then
    err "Could not build the server's dependency image to check $DEV_ENV_FILE."
    exit 1
  fi
  local status=0
  printf '%s' "$config" | docker run --rm -i -v "$ROOT/server/app:/app/app:ro" -w /app "$image" \
    /opt/venv/bin/python -m app.dev_env_check || status=$?
  case "$status" in
    0) ;;
    3)
      # Each step runs only when the one before succeeded. nuke fails when it
      # is cancelled or the volume survives, so .env is kept aside (never
      # overwriting an earlier copy) only after the data is really gone.
      err "The development stack does not start with these values (from $DEV_ENV_FILE, or exported in this shell)."
      err "Values exported in this shell: unset them. Values in $DEV_ENV_FILE: start over with generated secrets,"
      err "which DELETES the development data (nuke asks first):"
      err "  test ! -e $DEV_ENV_FILE.old && test ! -L $DEV_ENV_FILE.old && scripts/local.sh nuke && ln -T $DEV_ENV_FILE $DEV_ENV_FILE.old && rm $DEV_ENV_FILE && scripts/local.sh up -b -d"
      err "It stops at once if $DEV_ENV_FILE.old exists: move that file somewhere safe first."
      exit 1
      ;;
    *)
      err "The check of $DEV_ENV_FILE could not run (exit status $status). Stopped here."
      exit 1
      ;;
  esac
}

dev_compose() {
  docker compose -p "$DEV_PROJECT" --env-file "$ROOT/$DEV_ENV_FILE" -f "$ROOT/$DEV_COMPOSE_FILE" "$@"
}

# The image reference of a stage in scripts/toolchain/Dockerfile.
toolchain_image() {
  local image
  image="$(awk -v stage="$1" '$1 == "FROM" && $3 == "AS" && $4 == stage { print $2 }' "$ROOT/scripts/toolchain/Dockerfile")"
  if [[ -z "$image" ]]; then
    err "No toolchain image named $1 in scripts/toolchain/Dockerfile."
    return 1
  fi
  printf '%s\n' "$image"
}

pull_toolchain_images() {
  local stage image pid failed=0
  local -a pids=()
  for stage in "$@"; do
    image="$(toolchain_image "$stage")" || return 1
    docker image inspect "$image" >/dev/null 2>&1 && continue
    { docker pull --quiet "$image" || { sleep 5 && docker pull --quiet "$image"; }; } &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  return "$failed"
}

version() {
  tr -d '[:space:]' <"$ROOT/VERSION"
}

# $1 random bytes from the kernel's CSPRNG, as lowercase hex. Used for every
# secret the scripts generate. -v: od must not collapse repeated lines.
random_hex() {
  local hex
  hex="$(od -An -v -tx1 -N"$1" /dev/urandom | tr -d ' \n')" || return 1
  if ((${#hex} != $1 * 2)); then
    err "Could not read $1 random bytes."
    return 1
  fi
  printf '%s\n' "$hex"
}

FLUTTER_DOCKER_ARGS=()
flutter_run() {
  local image go_image go_volume src="${FLUTTER_SRC:-$ROOT}" cache="${FLUTTER_CACHE:-tildeck}"
  image="$(toolchain_image flutter)"
  go_image="$(toolchain_image golang)"
  go_volume="tildeck-go-${go_image: -12}"
  docker run --rm -v "$go_volume:/usr/local/go" "$go_image" true || return 1
  docker run --rm "${FLUTTER_DOCKER_ARGS[@]}" \
    -v "$src:/work" -w /work/app \
    -v "$cache-pub-cache:/root/.pub-cache" \
    -v "$cache-gradle-cache:/root/.gradle" \
    -v "$cache-android-ndk:/opt/android-sdk-linux/ndk" \
    -v "$cache-android-cmake:/opt/android-sdk-linux/cmake" \
    -v "$go_volume:/usr/local/go:ro" \
    -e PUB_CACHE=/root/.pub-cache \
    "$image" bash -c "trap 'chown -R $(id -u):$(id -g) /work/app' EXIT
      export PATH=\"\$PATH:/usr/local/go/bin\"
      flutter config --no-analytics >/dev/null 2>&1; set -e; $1"
}

sign_apk() {
  local built="$1" keystore="$2" signed="$3" tools=/opt/android-sdk-linux/build-tools/36.0.0
  cp "$built" "$signed" || return 1
  docker run --rm --network none \
    -v "$keystore:/release.keystore:ro" -v "$(cd "$(dirname "$signed")" && pwd):/out" \
    -e TILDECK_KEYSTORE_PASSWORD -e TILDECK_KEY_ALIAS -e TILDECK_KEY_PASSWORD \
    "$(toolchain_image flutter)" sh -c '
      "$1/apksigner" sign --v3-signing-enabled false --ks /release.keystore --ks-key-alias "$TILDECK_KEY_ALIAS" \
        --ks-pass env:TILDECK_KEYSTORE_PASSWORD --key-pass env:TILDECK_KEY_PASSWORD "/out/$2" &&
        "$1/zipalign" -c -P 16 4 "/out/$2" &&
        "$1/apksigner" verify --print-certs "/out/$2"' sign "$tools" "$(basename "$signed")"
}

ci_passed_on() {
  [[ "$(gh api "repos/{owner}/{repo}/commits/$1/check-runs?check_name=summary" \
    --jq 'any(.check_runs[]; .conclusion == "success")' 2>/dev/null)" == true ]]
}

ci_passed() {
  local head tree sha
  head="$(git rev-parse HEAD)"
  tree="$(git rev-parse 'HEAD^{tree}')"
  for sha in "$head" $(gh api "repos/{owner}/{repo}/commits/$head/pulls" --jq '.[].head.sha' 2>/dev/null); do
    [[ "$(gh api "repos/{owner}/{repo}/git/commits/$sha" --jq .tree.sha 2>/dev/null)" == "$tree" ]] || continue
    ci_passed_on "$sha" && return 0
  done
  return 1
}

# Build the server runtime image, with the panel, from a source tree.
# $1: the tree (a checkout or a worktree). $2: the image tag.
build_server_image() {
  local src="$1" tag="$2"
  docker build \
    --build-context "panel=$src/panel" \
    --build-arg "APP_VERSION=$(tr -d '[:space:]' <"$src/VERSION")" \
    --target runtime \
    -f "$src/server/Dockerfile" \
    -t "$tag" \
    "$src/server"
}

# Health of a container as Docker reports it: healthy, unhealthy, starting,
# or "none" when it has no health check or does not exist.
health_of() {
  docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1" 2>/dev/null || echo "none"
}

# Wait until a container is healthy. $1: the container. $2: seconds.
wait_healthy() {
  local name="$1" limit="${2:-120}" waited=0 status
  while ((waited < limit)); do
    status="$(health_of "$name")"
    case "$status" in
      healthy) return 0 ;;
      unhealthy)
        err "$name is unhealthy. Last log lines:"
        docker logs --tail 30 "$name" >&2 || true
        return 1
        ;;
    esac
    sleep 2
    waited=$((waited + 2))
  done
  err "$name did not become healthy within ${limit}s (status: $(health_of "$name"))."
  docker logs --tail 30 "$name" >&2 || true
  return 1
}

# The effective UID of a container's main process (PID 1). Not `id -u`
# through docker exec, which reports the exec session's user: the postgres
# image starts as root and drops to postgres, so only PID 1 tells the truth.
process_uid() {
  docker exec "$1" cat /proc/1/status 2>/dev/null | awk '/^Uid:/ { print $3; found = 1 } END { if (!found) print "unknown" }'
}

# A container must run exactly the image built for it (by id), and its main
# process must not be root. $1: the container. $2: the image tag.
verify_container_image() {
  local name="$1" image="$2" built running uid
  built="$(docker inspect --format '{{.Id}}' "$image" 2>/dev/null || true)"
  running="$(docker inspect --format '{{.Image}}' "$name" 2>/dev/null || true)"
  if [[ -z "$built" || "$built" != "$running" ]]; then
    err "$name does not run the current $image (built: ${built:0:19}, running: ${running:0:19})."
    return 1
  fi
  uid="$(process_uid "$name")"
  if [[ "$uid" == "0" || "$uid" == "unknown" ]]; then
    err "$name runs as UID $uid. Application containers must not run as root."
    return 1
  fi
  log "verified: $name runs $image (${built:7:12}) as UID $uid"
}

# Build the server's dependency stage, used to run server code outside the
# runtime image.
server_deps_image() {
  docker build -q --target deps -t tildeck-server:deps "$ROOT/server" >/dev/null || return 1
  printf 'tildeck-server:deps\n'
}

# Print the OpenAPI document the server code describes. Building the app
# needs the bootstrap values but never connects or encrypts, so it gets a
# one-time key and a database URL without credentials.
export_openapi() {
  local image key
  image="$(server_deps_image)" || return 1
  key="$(random_hex 32)" || return 1
  DATABASE_URL="postgresql+asyncpg://export@localhost:5432/export" CONFIG_ENCRYPTION_KEY="$key" \
    docker run --rm -e DATABASE_URL -e CONFIG_ENCRYPTION_KEY \
    -v "$ROOT/server/app:/app/app:ro" -w /app "$image" \
    /opt/venv/bin/python -m app.openapi_export
}

# Generate the Dart API client from an OpenAPI document into a directory.
# $1: the document, relative to the repository root. $2: the output
# directory, relative to the repository root; it is replaced.
generate_api_client() {
  local spec="$1" out="$2" image ignore
  image="$(toolchain_image openapi-generator)"
  # The ignore rules live in the committed package; read them before the
  # output directory (which may be that package) is replaced.
  ignore="$(cat "$ROOT/app/packages/tildeck_api/.openapi-generator-ignore")"
  rm -rf "${ROOT:?}/$out"
  mkdir -p "$ROOT/$out"
  printf '%s\n' "$ignore" >"$ROOT/$out/.openapi-generator-ignore"
  docker run --rm --user "$(id -u):$(id -g)" -v "$ROOT:/work" "$image" generate \
    -i "/work/$spec" -g dart -o "/work/$out" \
    --additional-properties=pubName=tildeck_api,pubDescription="Tildeck server API client generated from server/openapi.json",pubAuthor=Tildeck,pubHomepage=https://tildeck.com \
    --global-property=apiTests=false,modelTests=false,apiDocs=false,modelDocs=false \
    >/dev/null
  # On a Windows drive under WSL, replacing a directory tree that a
  # container just wrote leaves this shell's working directory handle stale
  # ("Unable to read current working directory"). Re-enter it by path.
  cd "$ROOT" || return 1
}

# A real sync server with its database, and a real relay agent in front of
# the test SSH server ($SSH_CONTAINER), for the tests that connect through a
# relay agent. Every secret is made for this run and reaches the containers
# through the environment of the docker client. The image is used by its id:
# another run may move the tag. The agent accepts plain HTTP only from its
# own machine, so it shares the server's network.
relay_test_containers() {
  local part
  for part in db server agent; do printf '%s\n' "${SSH_CONTAINER/sshd/relay-$part}"; done
}
start_test_relay() {
  local image db server agent db_password key account agent_token waited=0
  { read -r db && read -r server && read -r agent; } < <(relay_test_containers) || return 1
  db_password="$(random_hex 32)" || return 1
  key="$(random_hex 32)" || return 1
  image="$(docker build -q --build-context "agent=$ROOT/agent" --target test "$ROOT/server")" || return 1
  POSTGRES_PASSWORD="$db_password" docker run -d --name "$db" --network "$SSH_NET" \
    -e POSTGRES_USER=tildeck -e POSTGRES_PASSWORD -e POSTGRES_DB=tildeck \
    "$(toolchain_image postgres)" >/dev/null || return 1
  # Over TCP: the image answers on its socket already while it sets itself up.
  until docker exec "$db" pg_isready -h 127.0.0.1 -U tildeck -d tildeck >/dev/null 2>&1; do
    sleep 1
    waited=$((waited + 1))
    if ((waited >= 60)); then
      err "The database of the relay test did not become ready within 60s."
      return 1
    fi
  done
  DATABASE_URL="postgresql+asyncpg://tildeck:$db_password@$db:5432/tildeck" CONFIG_ENCRYPTION_KEY="$key" \
    docker run -d --name "$server" --network "$SSH_NET" \
    -e DATABASE_URL -e CONFIG_ENCRYPTION_KEY -e REGISTRATION_MODE=invite -e PYTHONPATH=/app \
    --health-interval 2s --health-timeout 5s --health-retries 60 \
    --health-cmd "python -c \"import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/api/health/ready', timeout=4)\"" \
    "$image" uvicorn app.main:app --host 0.0.0.0 --port 8080 --no-proxy-headers \
    --ws-per-message-deflate false --ws-max-size 65536 --ws-ping-timeout 600 >/dev/null || return 1
  wait_healthy "$server" 120 || return 1
  account="$(docker exec "$server" python tests/relay_test_account.py)" || return 1
  read -r agent_token TILDECK_TEST_RELAY_AGENT TILDECK_TEST_RELAY_TOKEN TILDECK_TEST_RELAY_DEVICE \
    TILDECK_TEST_TEAM_INVITES <<<"$account"
  export TILDECK_TEST_RELAY_TOKEN TILDECK_TEST_TEAM_INVITES
  TILDECK_AGENT_TOKEN="$agent_token" docker run -d --name "$agent" --network "container:$server" \
    -e TILDECK_SERVER=http://127.0.0.1:8080 -e TILDECK_AGENT_TOKEN -e "TILDECK_ALLOW=$SSH_CONTAINER:2222" \
    --health-interval 2s --health-timeout 5s --health-retries 30 --health-cmd "test -f /tmp/connected" \
    "$image" python tests/tildeck_agent.py >/dev/null || return 1
  wait_healthy "$agent" 60 || return 1
  FLUTTER_DOCKER_ARGS+=(
    -e "TILDECK_TEST_RELAY_SERVER=http://$server:8080"
    -e "TILDECK_TEST_RELAY_AGENT=$TILDECK_TEST_RELAY_AGENT"
    -e "TILDECK_TEST_RELAY_DEVICE=$TILDECK_TEST_RELAY_DEVICE"
    -e TILDECK_TEST_RELAY_TOKEN
    -e TILDECK_TEST_TEAM_INVITES
  )
}
