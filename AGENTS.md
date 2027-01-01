# AGENTS.md

## Project

Tildeck is a free, open source SSH client for Windows and Android (Flutter) with end-to-end encrypted sync through a self-hosted server (Python FastAPI, PostgreSQL, Docker Compose) and a web admin panel for operators (Nuxt, served by the server).

**Stage: product implementation** (the foundation is done). The order and status of the product steps are in the plan's "Product implementation plan". The security model, [docs/security-model.md](docs/security-model.md), is approved; the architecture rules below say how to change it. What exists today: the repository baseline; the server in `server/` (FastAPI, settings registry, activity log, Alembic, health endpoints, `server/openapi.json`, one `server/Dockerfile` that also builds the panel); the admin panel in `panel/`; the relay agent in `agent/`, one Python file with its own image, documented in `docs/relay-agent.md` and `docs/relay-protocol.md`; the client in `app/` with the generated API client in `app/packages/tildeck_api`; `docker-compose.yml`, `.env.example`, and the development Compose template; `scripts/local.sh` and `scripts/verify.sh` with `scripts/lib/common.sh` and the toolchain pins in `scripts/toolchain/Dockerfile`. `scripts/windows.ps1` builds and runs the Windows client on Windows; `scripts/try-pr.sh` previews a pull request; `scripts/release.sh` cuts a release; `.github/workflows/test-version.yml` builds a version to try before one. CI (`.github/workflows/`) and Dependabot run on the public GitHub repository `Tildeck/tildeck`.

Before reporting work as done, run `scripts/verify.sh --changed` (or `--area <name>`) in WSL; it needs only Docker.

[docs/project-foundation.md](docs/project-foundation.md) is the desired state, not the current state. Do not assume that any file, directory, command, or script it describes exists. Check its status column and verify before relying on anything. Update the plan and this file as items become real.

## Repository policies

- Public-ready: all repository text, code, comments, identifiers, tests, commits, Issues, and pull requests are in English. Hebrew is allowed only in the locale files listed in the foundation plan. Tests load Hebrew samples from those files.
- Keep the repository root minimal. Every root file must be listed and justified in the foundation plan.
- Workflow scripts live under `scripts/`: WSL Bash `local.sh`, `verify.sh`, `try-pr.sh`, `release.sh`, and `windows.ps1` for the Windows desktop client only. Do not add other alternate-shell scripts.
- Commit lockfiles and install from them.
- Record user-visible and operational changes under `Unreleased` in `CHANGELOG.md`. Do not bump the version in pull requests; the release workflow does that.
- Never commit secrets, `.env`, `docker-compose-dev.yml`, or signing keys.
- Pay (the `MosesGroups/payments` repository) is the design reference for the admin panel. Its code may be reused here under Apache-2.0 (confirmed by Shlomi); adapt it to Tildeck and leave out Pay-specific parts (Cardcom, CRM, Entra).

## Architecture rules

- Plaintext user secrets exist only in the client. The server stores and returns opaque ciphertext and metadata. Neither the server nor the admin panel may need or expose plaintext vault data.
- Never log passwords, private keys, vault contents, tokens, or secret settings, in any component.
- Cryptography uses established primitives through libsodium exactly as defined in [docs/security-model.md](docs/security-model.md). Do not invent cryptographic constructions. Work that changes the model is done in phases: bring Shlomi the product decisions of a phase before writing its code, and put the code, its tests, and only the part of the model that this phase needs in one pull request. Do not ask him to approve the text of the model: his product decisions and his approval of the merge are enough.
- There is no password reset. Recovery works only through the user's recovery key.
- Settings: every operator setting is declared once in the server's settings registry and is editable in the admin panel. A set environment variable wins and locks the field; the admin API refuses writes to locked settings. Stored values are encrypted at rest and every change is written to the activity log. Sensitive values (passwords, keys, tokens, credentials) are never returned by any API or displayed in the panel, not even read-only or when set by the environment; the panel shows only their state. Only bootstrap values (database connection, settings encryption key) are environment-only.
- User-facing strings, including email content, go through the localization system in English and Hebrew from the start. UIs support RTL and LTR and light and dark themes. Terminal content is always LTR.
- The server returns stable error codes. Clients map them to localized messages.
- The server's committed OpenAPI document is the client and server contract. The app's Dart API client (`app/packages/tildeck_api`) is generated from it; never edit generated code by hand. Change the server, run `scripts/local.sh contract` (re-exports the document and regenerates the client), and commit all three together.

## Test versions

A test version is the Android APK, signed with the release key, and the Windows installer. Both install over the regular app. Make one only when Shlomi asks for it. The server and the relay agent are not part of it.

1. Start a new run for every version. It takes about 7 minutes, and `gh` prints the address of the run.
   - A pre-release from `main` (`X.Y.Z-beta.N`): `gh workflow run test-version.yml --ref main`. The run publishes it on GitHub as a Pre-release.
   - A version from an open pull request (`X.Y.Z-pr<number>.N`): `gh workflow run test-version.yml --ref <branch of the pull request>`. The branch must contain the current `main`, and its CI must have passed.
2. For a pull request, download the files with `gh run download <run> -p android -p 'tildeck-*' -D <folder>` and hand them to Shlomi. They are never published.
3. For a pull request, delete the run with `gh run delete <run>`, also when it failed or the download did not work. Until then, anybody who is signed in to GitHub can download its files.

A test version works on the user's real data. Before Shlomi installs one, check whether its changes write data that the last release cannot read, and tell him.

## Known traps

- Run Docker from WSL in a login shell (`bash -l`). Otherwise the Docker Desktop credential helper is not on `PATH` and pulls fail with "error getting credentials".
- The repository path contains a space (`/mnt/c/Users/Shlomi Porush/...`). Quote every path in scripts.
- `server/Dockerfile` builds the panel from a named build context: `docker build --build-context panel=./panel -f server/Dockerfile ./server`.
- The server's test stage takes the agent the same way, because the relay tests run it: `docker build --build-context agent=./agent --target test ./server`. `scripts/verify.sh --area server` does this.
- The relay agent accepts plain HTTP only for its own machine. To run it against the development stack, build it with `docker build -t tildeck-agent:dev ./agent` and give it the server's network: `docker run --rm --network container:tildeck-server-dev --env-file <file> tildeck-agent:dev`, with `TILDECK_SERVER=http://127.0.0.1:8080` in the file. Keep the file outside the repository: it holds the agent's token.
- `docker-compose-dev.yml` is machine-local. Create it once with `cp docs/development/docker-compose-dev.example.yml docker-compose-dev.yml`. Do not copy `.env.example` to `.env`: the first `scripts/local.sh up` creates `.env` with generated secrets, readable only by its owner, and the stack refuses placeholder values. Every checkout and worktree on a machine shares one development stack and database, so another checkout needs a copy of the `.env` that created it; with a different one its server cannot sign in to PostgreSQL.
- PostgreSQL 18 images keep data under `/var/lib/postgresql`, not `/var/lib/postgresql/data`.
- Flutter, Dart, and the OpenAPI generator run only in the toolchain containers (`flutter_run` in `scripts/lib/common.sh`). Client golden images are platform-specific: regenerate them in the container (`flutter test --update-goldens`), never on Windows.
- `app/lib/l10n/app_localizations*.dart` is generated and not committed; `flutter pub get` creates it.
- Pin every GitHub Action by full commit SHA with the version in a comment, and never interpolate `${{ }}` into `run:` scripts; pass values through `env:`.
- Commit with the repository-local noreply email (`git config user.email` in this checkout). The GitHub account rejects pushes whose commits carry a private email.
- A container's runtime UID is the UID of its PID 1. `docker exec ... id -u` reports the exec session's user instead.

- Flutter's native build hooks fail on Windows when the Flutter SDK path contains a space (`'C:\Users\First' is not recognized`). Install Flutter at a path without spaces, such as `C:\src\flutter`; `scripts/windows.ps1` refuses otherwise.
- The client contains a library written in Go (`app/packages/tildeck_mssql`), which its build hook compiles. `flutter_run` gives the Flutter container the pinned Go; on Windows, Go and GCC must be on `PATH`. A Flutter container started by hand has no Go, and even `flutter test` fails there.
- Flutter cannot build the Windows desktop app from WSL or Linux. Use `scripts/windows.ps1` locally; CI builds it on a Windows runner.
- Android blocks cleartext HTTP by default, so sync deployments need HTTPS.
- The Android application ID `com.tildeck.app` cannot change after the first public release.
- The repository lives on a Windows drive. PostgreSQL cannot initialize on a bind mount of a Windows drive, so development uses a named volume (approved exception).

## Docker

Docker runs the sync server (which also serves the admin panel) and PostgreSQL. The development stack is `scripts/local.sh` on `http://localhost:8280`.

- `docker-compose.yml` (tracked) is the production file and references published GHCR images. `docker-compose-dev.yml` (root, ignored, never committed) is the machine-local development file and references explicit `:dev` images such as `tildeck-server:dev`. Use it only through `scripts/local.sh`. If it is missing, `local.sh` must fail with a clear message and never fall back to the production file.
- Neither Compose file may contain `build:`. Scripts build images explicitly. A CI guard enforces this.
- Container runtime variables come from `.env` through `env_file`. `.env.example` is the tracked contract with placeholder values only. Keep Compose interpolation to values Compose itself needs (image tag, host data directory).
- Every application container runs as a dedicated non-root user. Verification fails if an application process runs as UID 0.
- Every long-running container has a real health check: the server image's health check command calls the readiness endpoint, which checks including the database; PostgreSQL uses `pg_isready`.
- Production PostgreSQL data lives in a bind-mounted host directory writable by the container's `postgres` UID. Back up with `pg_dump`. Ordinary `down` keeps the data; only the confirmed `nuke` operation removes it.
- Logs go to stdout and stderr.
