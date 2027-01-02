# Tildeck Project Foundation

Status: Foundation implemented; product implementation in progress (see [Product implementation plan](#product-implementation-plan))

This document separates the repository's current state from the approved foundation that a later implementation task must build. A planned item does not exist until its status and verification evidence say otherwise. Nothing described as planned in this document is implemented.

## Current truth

Updated on 2026-11-22.

- Git repository on branch `main`, pushed to the public GitHub repository `Tildeck/tildeck` (created 2026-09-30 with Shlomi's authorization as a private repository, public when checked on 2026-11-22). Commits use the GitHub noreply address, set in this repository's local Git config, because the account blocks pushes that expose a private email. The repository baseline, the server in `server/`, the admin panel in `panel/`, the client in `app/`, both Compose files (the development one as the tracked template `docs/development/docker-compose-dev.example.yml`), `.env.example`, `scripts/local.sh`, and `scripts/verify.sh` exist (see the implementation plan statuses). All workflow scripts, the CI workflows, and the Dependabot configuration exist; CI and Dependabot run on GitHub. The publish workflow has never run, and no release or tag exists.
- The server and panel toolchains run in containers pinned by digest in `server/Dockerfile`: `python:3.14-slim`, `uv` 0.12.9, and `node:26-alpine`. PostgreSQL is `postgres:18`, pinned by digest in both Compose files. `scripts/toolchain/Dockerfile` pins by digest the Flutter toolchain (`ghcr.io/cirruslabs/flutter:3.44.0`: Flutter 3.44.0, Dart 3.12, Android SDK 36, Java 21), OpenAPI Generator v7.28.0, shellcheck v0.12.0, shfmt v3.15.0, actionlint 1.7.12, `python:3.15-slim` for the repository guards, Go 1.27.5 for the SQL Server driver, the OpenSSH and BusyBox (1.38) test servers, and the test databases (`postgres:16`, the oldest supported version, `postgres:18`, `mysql:8.4`, `mariadb:11.8`, and SQL Server 2022). Dependabot proposes updates to these pins.
- On the earlier host, Docker from WSL had to run in a login shell (`bash -l`); outside it, the Docker Desktop credential helper was not on `PATH` and image pulls failed. On the 2026-11-22 host, the helper is on `PATH` and a pull from a non-login shell works; a login shell works on both.
- The GitHub organization `Tildeck` exists (created by Shlomi); its settings match his other organizations (checked 2026-09-29).
- Repository settings (2026-09-30): private; squash merge only with the pull request title and body; branches deleted after merge; issues on, wiki and projects off; description and homepage `https://tildeck.com`; Dependabot alerts and security updates on; Actions token read-only by default (organization setting); focused labels (`area:*`, `priority:*`, `nature:*`); an empty `release` environment for the Android signing secrets. Not available while the repository is private on the free plan, and to be enabled when it becomes public: branch protection or rulesets requiring the `summary` check, secret scanning and push protection, and private vulnerability reporting. The GitHub CLI on the host is authenticated as `ShlomiPorush` with `repo` and `workflow` scopes.
- Repository settings (2026-11-22): public; a ruleset on `main` blocks deletion and force pushes and requires a pull request (squash merge only) and the `summary` check, and repository administrators may bypass it; secret scanning and push protection on; private vulnerability reporting on; the default Actions token is read-only (repository setting); the `release` environment still has no secrets.
- CI on GitHub (checked 2026-11-22): pull request runs use change detection. A documentation-only pull request ran `guards` as its only verify area and `summary` passed (run 37011653536); a panel-only pull request ran the panel, image, and guards areas and skipped the Windows build (run 39518630384). The weekly scheduled sweep failed in `dependency-audit` on every run from 2026-10-05 to 2026-11-16, all before the dependency update in #134. A manual full run on the merge commit of #134 (run 45030891171) passed in every job, `dependency-audit` and the Windows build included.
- The domain `tildeck.com` is registered by Shlomi at Cloudflare. No DNS records or services are configured for the project.
- Host on 2026-11-22: Windows 11 Pro with WSL 2 distribution `Ubuntu` (Ubuntu 26.04.1 LTS) and Docker Desktop. Tools on Windows: `git`, `docker`, `gh`, and `node`; Flutter and the Visual Studio Build Tools are not installed, so `scripts/windows.ps1` cannot build the Windows client on this host yet. Tools inside `Ubuntu`: `git`, `docker`, and `gh`.
- The earlier host, recorded from 2026-09-28 to 2026-09-30:
  - Host: Windows 10 Pro with WSL 2 distribution `Ubuntu-26.04` and Docker Desktop.
  - Tools on the Windows host: `git`, `docker`, `gh`, Visual Studio Build Tools 2022 (17.14) with the C++ desktop tools, and Flutter 3.44.0 (the pinned version, revision 559ffa3f75, installed on 2026-09-30 with Shlomi's approval at `C:\src\flutter`, on the user PATH; first installed under the user profile, then moved, because Flutter's native build hooks fail when the SDK path contains a space). Not installed: `node`.
  - Tools inside `Ubuntu-26.04`: `git`, `docker`. Not installed: `flutter`, `dart`, `node`, `java`, `shellcheck`, `shfmt`.
- Verified on 2026-09-28 inside WSL with only Docker: the server test image builds, `ruff check` and `ruff format --check` pass, and 19 pytest tests pass against a throwaway PostgreSQL 18 container. The panel passes `eslint` and `nuxt typecheck` in the `panel-check` stage. The runtime image builds with the panel.
- Verified on 2026-09-28 with `scripts/local.sh`: it fails with a clear message when `docker-compose-dev.yml` is missing; `up -b -d` builds the image and brings both services to healthy; the server's PID 1 runs as UID 999 and runs the freshly built image; a row written before `down` is still there after `up`. The panel shell was screenshotted with Playwright (Chromium) in English LTR and Hebrew RTL, light and dark, at 1280x800 and 390x844, including the mobile menu and the language and theme toggles, with the Heebo font loaded and no console errors.
- Verified on 2026-09-30 inside WSL with only Docker: in the Flutter toolchain container, `dart format` is clean, `flutter analyze` finds no issues, and 10 tests pass (6 server-check tests and 4 golden images). `scripts/local.sh apk` builds a debug APK whose badging reads package `com.tildeck.app`, label `Tildeck`, target SDK 36, with the INTERNET permission. `scripts/local.sh contract` re-exports `server/openapi.json` unchanged and regenerates the Dart client. `scripts/windows.ps1` stopped with a clear message naming the missing Flutter before it was installed (PowerShell 7 and Windows PowerShell 5.1); after the install, `check` passes, `build` produces `out\windows\tildeck.exe` with the working tree unchanged, and the executable starts a responsive window titled Tildeck. The window content could not be captured from the automation session (the Flutter surface is GPU-rendered), so the rendered Windows screen has not been inspected; the same widgets are covered by the golden images. The Windows and Android launcher icons are still Flutter's defaults until the logo is decided.
- Verified on 2026-09-30: `scripts/verify.sh` passes a full run in WSL with only Docker in 162 seconds (server: ruff and 19 pytest tests against a throwaway PostgreSQL; panel: lint, type checks, static build; image: runtime image with the panel, UID 999, health check on `/api/health/ready`; app: format, analyze, 10 tests, debug APK; contract: no drift; guards) and leaves no containers, networks, or temporary files. Each of these faults, introduced on purpose and then reverted, fails its area with a clear message: Hebrew in a code file, a Unicode dash in documentation, a missing Hebrew locale key, `build:` in a Compose file, CRLF in a script, a stale `server/openapi.json`, and a hand-edited generated client. `--changed` selects only `guards` for a documentation change, `panel image guards` for a panel change, and every area for a change to shared tooling.
- Verified on 2026-09-30: `scripts/try-pr.sh --ref` on a throwaway branch with a server change carrying a new migration, a panel change, and an app change snapshotted the database, rebuilt and restarted only the server (verified image, UID 999), migrated to the new revision, served the changed panel, and built an APK; `restore` returned the database to its previous migration and rows (a row written during the preview was gone, the earlier row kept), rebuilt the server from the working tree, and removed the worktree, with the checkout untouched. Fetching a real pull request (`refs/pull/N/head`) is untested until the GitHub repository exists.
- Verified on 2026-09-30: `scripts/release.sh` changes nothing in a dry run and lists every preflight problem; a real run refuses without `--bump` or with preflight problems. A real `--bump minor` run in a temporary clone against a local bare repository as origin ran the full verify, committed only `VERSION` (0.1.0), `app/pubspec.yaml` (0.1.0+1000), and `CHANGELOG.md`, created the annotated tag `v0.1.0`, and pushed without force; a second run refused with nothing under Unreleased.
- Verified on 2026-09-30: actionlint passes on all workflows (it is part of the guards), `.github/dependabot.yml` validates against the SchemaStore schema, a release APK built with a throwaway keystore through the same variables as the publish workflow is signed with that key (and with the debug key when none is given), the changelog section extraction returns exactly one version's section, and a stale `pubspec.lock`, `uv.lock`, or `package-lock.json` fails its build. The workflows themselves have not run on GitHub.
- Verified on 2026-09-28: the production `docker-compose.yml` ran end to end from a temporary directory with a bind-mounted data directory, the development image tagged as a release, and a generated key. Both services became healthy, both PID 1 processes ran as UID 999 with a read-only server root filesystem, `APP_ENV` was forced to `production`, and with a placeholder key the server refused to start. Everything was removed afterwards.

## Product intent and boundaries

**Problem.** Cross-device SSH clients that sync hosts, keys, and settings between desktop and mobile charge a subscription for sync. Tildeck is a free, open source SSH client with end-to-end encrypted sync through a server that users run themselves.

**Intended users.**

- End users: developers and operators who manage servers from a Windows computer and an Android phone.
- Operators: whoever runs a Tildeck sync server, for themselves, a family, or a team. They manage it through a web admin panel.

**Stage.** Product implementation; see the [Product implementation plan](#product-implementation-plan).

**First release scope (product, after the foundation):**

- Client: host management with groups, SSH sessions in tabs, password and key authentication, host key verification, basic SFTP, a local encrypted vault, and end-to-end encrypted sync.
- Accounts: registration, email verification, new-device approval, security notifications, and a recovery key. There is no password reset, by design.
- Server: authentication, device management, and storage of opaque encrypted records.
- Admin panel: first-run setup, users and devices, all server settings, and an activity log.

**Later:** port forwarding, snippets, and other client features, each approved separately.

**Non-goals for the first release:**

- macOS, iOS, and Linux desktop clients.
- A hosted public sync service, paid tiers, or billing.
- Server-side or admin access to plaintext user data. Neither the server nor an administrator can read vault contents.
- Telemetry or analytics.
- Password reset. A lost master password without the recovery key means the synced data is lost. Shlomi accepted this.

**Deployment shape.** Users install the client from GitHub Releases (Android APK, Windows package). Operators run the sync server with Docker Compose: one server container that also serves the admin panel, and one PostgreSQL container. Email is sent through an SMTP provider chosen by the operator.

**Constraints that shape the architecture:**

- Zero cost to use. No paid certificates, stores, or services are required to install or run the product.
- Secrets never leave a device unencrypted. Encryption, decryption, and key derivation happen only in the client.
- Android blocks cleartext HTTP by default, so a real sync deployment needs HTTPS in front of the server.

## Preparation decisions

| Decision | Status | Choice | Rationale or blocker |
|---|---|---|---|
| Project name | Approved | Tildeck | Chosen by Shlomi after availability checks on GitHub, pub.dev, Google Play, domains, and web search. |
| Domain and identifiers | Approved | `tildeck.com`; Android application ID `com.tildeck.app` | Shlomi owns `tildeck.com`. The application ID cannot change after the first public release. |
| Publication posture | Approved | Public-ready open source | Shlomi chose a public open source project. |
| License | Approved | Apache-2.0 for all code | Simple, widely adopted, includes a patent grant. |
| Repository language | Approved | English, with Hebrew only in the listed locale files | Follows from the public-ready posture. |
| Client platforms | Approved | Windows and Android | Shlomi limited the first release to the platforms he uses. |
| Client technology | Approved | Flutter (Dart) | One codebase for Windows and Android, native terminal rendering, good touch and keyboard handling on Android. |
| SSH and terminal libraries | Provisional | `dartssh2` for SSH and SFTP, `xterm` (xterm.dart) for the terminal | Checked 2026-09-30: `dartssh2` 4.1.0 (MIT) is maintained by vicajilau, released 2026-09-04, one open issue. `xterm` 4.0.0 (MIT) was last released 2024-02 and last committed 2025-06 with 108 open issues: a maintenance risk, judged in practice in product step 2. |
| Sync model | Approved | Own sync server with end-to-end encryption | Shlomi chose this over syncing through third-party storage. |
| Server technology | Approved | Python with FastAPI, SQLAlchemy (async), asyncpg, and Alembic, managed with `uv` | The same stack as Pay's backend, which Shlomi knows. Proven Pay code (settings registry, settings encryption, activity log, email, migrations) can be reused. |
| Client and server contract | Approved | The server's OpenAPI document is the contract. The Dart client code for the API is generated from it, and CI fails when the committed OpenAPI document or the generated client is out of date. | Client and server are in different languages; generation plus a CI check keeps them from drifting apart. |
| Database | Approved | PostgreSQL 16 or newer | Shlomi chose PostgreSQL over SQLite, and chose version 16 as the oldest supported one (2026-12-17). The server tests run on 16 and on the version in the Compose files. Cost accepted: a second container, `pg_dump` backups, and major-version upgrade procedures. |
| Admin panel | Approved | Web admin panel in the first release, with the look and feel of Shlomi's Pay admin panel | Shlomi's requirement. Management and oversight belong in an admin interface. |
| Admin panel technology | Approved | Nuxt (Vue) with Tailwind, `@nuxtjs/i18n`, and `@nuxtjs/color-mode`, built as a static single-page app and served by the server | This is the stack of the Pay panel, which is the design reference. Flutter Web cannot reproduce that look without rebuilding it. A static build keeps one server container. |
| Reuse of Pay code | Approved | Code from Pay (`MosesGroups/payments`) may be reused in Tildeck under Apache-2.0 | Shlomi confirmed the right to release it under this license. |
| Settings model | Approved | Every operator setting is editable in the admin panel. A set environment variable wins and locks the field in the panel. | Shlomi's requirement, the same ruling as in Pay. See [Settings model](#settings-model). |
| Email | Approved | SMTP to an operator-chosen provider, configured as ordinary settings | Shlomi handles provider selection. See [Accounts, authentication, and email](#accounts-authentication-and-email). |
| Recovery | Approved | Recovery key issued at registration; no password reset | Shlomi accepted this. |
| Docker | Approved | Docker Compose for the server and PostgreSQL, in production and development | The server ships as a container image and depends on PostgreSQL. |
| Container registry | Provisional | GitHub Container Registry (GHCR) | Free for public images and integrated with GitHub Actions. |
| Build toolchains | Approved | Pinned toolchain containers for Flutter with the Android SDK, for Node, and for Python with `uv`, invoked by the workflow scripts | Shlomi chose containers. WSL needs only Docker, and local, CI, and release builds are identical. |
| Windows client builds | Approved | CI builds on a Windows runner; a PowerShell script for local Windows builds and runs | Flutter cannot build Windows desktop apps from WSL. Shlomi explicitly requested the PowerShell script. |
| Workflow scripts | Approved | WSL Bash `.sh` files under `scripts/`, plus the requested Windows script | Repository baseline, with the documented Windows exception. |
| Root layout | Approved | Minimal root with every file justified | Repository baseline. See [Planned repository root](#planned-repository-root). |
| Cryptography design | Approved (2026-09-30) in [docs/security-model.md](security-model.md) | Argon2id from the master password; separate derived key-encryption key and authentication key; a random vault key wrapped by the password and by the recovery key; per-record XChaCha20-Poly1305 via libsodium | Established primitives with an audited library. Vault and sync code merge only after the document is approved. |
| Admin panel sign-in | Approved (2026-09-30) | Separate administrator accounts with a password and mandatory TOTP, the first one created in first-run setup with a one-time setup token from the server log | The panel manages the server, not vaults, so it does not need vault keys. Pay's Entra sign-in does not fit a public self-hosted product. |
| Release artifacts | Provisional | Android APK, Windows package, server image in GHCR, all from one tagged release | Windows package format (zip, MSIX, or installer) is deferred. |
| Versioning | Provisional | One SemVer version for the whole product; single source of truth is a root `VERSION` file, as in Pay; the release workflow writes it into `app/pubspec.yaml`, and the server image and panel receive it at build time | Client, server, and panel ship together and share a contract. Three ecosystems need one neutral source. |
| Development database storage | Approved | Named volume in development, bind mount in production | PostgreSQL's `initdb` cannot set the permissions it needs on a bind mount of a Windows drive, and the repository lives on `C:`. Pay and hub use the same exception. |
| TLS termination | Approved | The operator's own TLS reverse proxy; Tildeck does not bundle one. Development and phone testing go through Shlomi's existing HTTPS proxy | Shlomi has a proxy ready (2026-09-30). |
| Client cryptography library | Approved | `sodium` 4.0.4, which builds libsodium 1.0.21 from source through a native build hook (verified on Linux, Windows with MSVC, and Android with the NDK) | The last release that supports Dart 3.12 in the pinned Flutter 3.44; 4.1 needs Dart 3.13. `sodium_libs` is discontinued, and `flutter_sodium` is unmaintained. |
| Product scope of the working version | Approved (2026-09-30) | The full first-release scope, built in the order of the product implementation plan | Shlomi: the proof of concept is a product that works. |
| Brand colors and mark | Provisional | Deep teal ink desk band with a bright teal accent; the mark is a tilde stroke on a rounded tile (`panel/public/favicon.svg`, `panel/app/components/AppLogo.vue`) | Proposed during the panel shell; awaiting Shlomi's review of the screenshots. No purple. |

## Publication and language policy

Tildeck is public-ready. Repository documentation, `AGENTS.md`, code, comments, identifiers, fixtures, tests, commit messages, Issues, pull requests, and review discussion are in English.

Hebrew text is allowed only in these locale files, whose exact paths are finalized when they are created:

- `app/lib/l10n/app_he.arb` (client)
- `panel/i18n/locales/he.json` (admin panel)
- `server/app/locales/he.json` (server emails and email link pages)

A CI guard scans all tracked text files for Hebrew characters and excludes only those exact paths. Tests that need Hebrew samples load them from the locale files.

## Planned architecture

| Component | Responsibility | Expected path | Status | Dependencies or blockers |
|---|---|---|---|---|
| Client app | Flutter app for Windows and Android: UI, SSH, terminal, SFTP, local vault, sync client, key derivation, encryption | `app/` | Exists | None |
| Sync server | FastAPI service: HTTP API for accounts, devices, and encrypted records; settings registry; email; serves the admin panel; CLI commands for operators | `server/` | Exists (accounts, devices, sync, admin API); operator CLI commands not built | None |
| API contract | Committed OpenAPI document exported from the server, including the protocol version and stable error codes | `server/openapi.json` | Exists | Sync server |
| Generated API client | Dart API client generated from the OpenAPI document and used by the app | `app/packages/tildeck_api/` (generated path package) | Exists | Regenerate with `scripts/local.sh contract` |
| SQL Server driver | Microsoft's `go-mssqldb`, built from Go into a library for each platform by a Dart build hook, and called through FFI. It gets its bytes from the SSH channel and opens no connection of its own | `app/packages/tildeck_mssql/` | Exists | Go and a C compiler in the client build |
| Admin panel | Web UI for operators: first-run setup, users, devices, settings, activity log | `panel/` | Exists | None |
| Database | PostgreSQL storing accounts, devices, encrypted records, settings, and the activity log | Container from the official image | Exists (Compose) | Docker |
| Database migrations | Versioned, forward-only Alembic migrations applied by the server | `server/app/migrations/` | Exists (0001 to 0013) | Sync server |
| Relay agent | A small container next to machines on a private network; it passes SSH connections of one account's devices to the addresses on its list, through the sync server | `agent/`, `server/app/relay.py`, `app/lib/ssh/relay.dart` | Exists ([relay-agent.md](relay-agent.md), [relay-protocol.md](relay-protocol.md)); its image is published with the first release | Sync server |
| Workflow scripts | Local, verify, try-PR, release, and the Windows client script | `scripts/` | Exist | Toolchain containers |
| CI | Path-filtered GitHub Actions | `.github/workflows/` | Runs on GitHub | GitHub repository |
| Documentation | Foundation plan, security model, self-hosting guide | `docs/` | Exists; the self-hosting guide is `docs/deployment.md` | None |

**Load-bearing boundaries:**

- Plaintext user secrets exist only in the client. The server API accepts and returns ciphertext and metadata only (record ID, revision, deletion marker, timestamps).
- Conflicts resolve per record: the server accepts a change only as the next version of its record and answers any other as a conflict. When the server's version of a record conflicts with a local change still waiting to sync, the client keeps the side with the newer `modified_at` (the server's side on a tie), and an edit wins against a deletion. When the server no longer has a version it accepted earlier, the client holds its change and tells the user instead (see "A server that goes back"). Deletions are kept as tombstones so they propagate to every device.
- The sync protocol is versioned. The server rejects an unsupported client with a stable error code, and the client shows a localized message.
- The admin panel talks only to the server's admin API. It never sees vault contents, and an administrator cannot read or decrypt user data.
- Terminal content is always rendered left-to-right, even when the surrounding UI is right-to-left.

## Settings model

Adopted from Pay's settings ruling:

- Every operator setting is declared once in a server-side registry with its key, environment variable, type, default, whether it is secret, and a description.
- Every registered setting is editable in the admin panel.
- A set environment variable wins over the stored value and locks the field. The panel shows that the value comes from the environment and does not allow editing it. The admin API reports the lock and refuses writes to a locked setting.
- Stored values are encrypted at rest.
- Sensitive values (passwords, keys, tokens, connection strings with credentials) are never returned by any API and never displayed in the panel, not even read-only and not when they come from the environment. The panel shows only their state: not configured, configured, or set by the environment.
- Every change is recorded in the activity log with the administrator, the time, and the setting key, never the value of a sensitive setting.

**Bootstrap exception.** A small set of values must exist before the server can reach its database or decrypt stored settings: the database connection and the settings encryption key. These are environment-only by necessity. The panel shows only that they are set, never their values. The list is kept minimal and documented in `.env.example`.

**Settings so far:** SMTP host, port, security mode (STARTTLS, TLS, or none for a local relay), username, password, and sender address; public server URL; registration mode (closed, invite, or open); days a device may stay idle before signing in again; and sign-in rate limits per account and per client address. The final list is set in the sync and panel phases.

## Accounts, authentication, and email

- The client derives two keys from the master password with Argon2id: an encryption key that never leaves the device, and an authentication key that is sent to the server. The server stores only a salted hash of the authentication key.
- Sign-in issues a token per device. Each device can be revoked on its own.
- Registration issues a recovery key that the user stores. There is no password reset.
- The server sends email through SMTP: address verification at registration, approval of a new device, and security notifications (device added, device revoked, master password changed, recovery key used). It never sends a password reset. Every message has an HTML part and a plain-text part with the same content (`server/app/mail_layout.py`).
- Without SMTP configured, the server stays safe: open registration is unavailable, users are created by an administrator, new devices are approved from an already signed-in device, and the panel shows that email notifications are off.
- Email content is localized in English and Hebrew using the user's language, through the localization system.
- Sign-in attempts are rate-limited, and security events are recorded in the activity log.

## Admin panel

- The look and feel follow the Pay admin panel: layout, typography (Heebo), component patterns, light and dark themes, and Hebrew RTL and English LTR.
- Tildeck has its own brand mark and colors, not purple. Pay's brand is not reused.
- Pay's design and code may be reused. Shlomi confirmed that Pay code may be released under Apache-2.0. Reused code is adapted to Tildeck's brand and domain, and Pay-specific parts (Cardcom, CRM, Entra) are not carried over.
- Screens for the first release: first-run setup, dashboard, users, devices, settings, and activity log.

## Planned repository root

| Root file | Git tracking policy | Why this exact root location is required | Status |
|---|---|---|---|
| `README.md` | Tracked | GitHub and contributor convention | Exists |
| `AGENTS.md` | Tracked | Agent instruction discovery convention | Exists |
| `LICENSE` | Tracked | GitHub license detection and Apache-2.0 convention | Exists |
| `CHANGELOG.md` | Tracked | Release workflow and contributor convention | Exists |
| `.gitignore` | Tracked | Git reads repository-wide rules from the root | Exists |
| `.gitattributes` | Tracked | Git reads it from the root; enforces LF for scripts and text files | Exists |
| `VERSION` | Tracked | The single product version shared by the client, server, and panel; read by the release workflow and the image builds. No single ecosystem directory owns it. | Exists |
| `docker-compose.yml` | Tracked | Production deployment file, run by operators from the repository root | Exists |
| `docker-compose-dev.yml` | Ignored (exact path in `.gitignore`) | Machine-local development Compose file required at the root by the Docker contract, used only by `scripts/local.sh` | Template exists at `docs/development/docker-compose-dev.example.yml`; the root copy is machine-local |
| `.env.example` | Tracked | Environment contract next to `docker-compose.yml` | Exists |
| `.env` | Ignored | Real operator values next to `docker-compose.yml`; never committed | Planned (machine-local) |

Everything else lives in purpose-specific directories: `app/pubspec.yaml` and `app/pubspec.lock` in `app/`, `server/pyproject.toml` and `server/uv.lock` in `server/`, `panel/package.json` and `panel/package-lock.json` in `panel/`, `SECURITY.md` and `CONTRIBUTING.md` in `.github/`, workflows and Dependabot in `.github/`, and scripts in `scripts/`.

## Containers

| Service | Runtime user | Health check | Persistent state | Bind-mounted host directory | Named-volume exception | Backup lifecycle |
|---|---|---|---|---|---|---|
| `server` (API and static admin panel) | Dedicated non-root user declared in the final image | A health check command in the image that calls the readiness endpoint, which checks database connectivity | None | None | None | Not applicable |
| `postgres` | `postgres` (the official image drops root before starting the database) | `pg_isready` against the application database | Database files, including settings and the activity log | Production: host directory set by an operator variable, writable by the container's `postgres` UID | Development only: a named volume, because `initdb` cannot set the required permissions on a bind mount of a Windows drive | `pg_dump` to a host directory; restore with `pg_restore` into a fresh database. Ordinary `down` keeps the data. Only the confirmed `nuke` operation removes it. |

**Docker rules that apply:**

- `docker-compose.yml` references published GHCR images. `docker-compose-dev.yml` references explicit development images such as `tildeck-server:dev`. Neither file contains `build:`, and a CI guard enforces this.
- Container runtime variables come from `.env` through `env_file`. Compose interpolation is limited to values Compose itself needs, such as the image tag and the host data directory.
- `.env.example` lists the bootstrap variables and the optional setting overrides, with placeholder values only.
- Logs go to stdout and stderr.
- The self-hosting guide documents PostgreSQL major upgrades with dump and restore before the first release.

## Foundation implementation plan

The foundation task builds infrastructure only. It includes minimal client, server, and panel shells because the workflows and CI need real artifacts to build and verify. It does not include product features.

| Order | Deliverable | Status | Acceptance criteria | Required verification |
|---|---|---|---|---|
| 1 | Repository baseline | Done, except `.env.example` which comes with deliverable 6 | `git init` with default branch `main`; `LICENSE` (Apache-2.0), `.gitignore`, `.gitattributes`, `CHANGELOG.md` with an `Unreleased` section, `VERSION`; root matches the table above | `git ls-files` matches the root inventory; `.env` and `docker-compose-dev.yml` are ignored and `.env.example` is tracked |
| 2 | Toolchain containers | Done: the Bash scripts and the containerized CI jobs use the pinned toolchain images; the Windows build job installs the pinned Flutter and Go versions on its runner | Pinned Flutter-with-Android-SDK, Node, and Python-with-`uv` toolchain images, referenced by digest, used by all Bash scripts | The server, panel, and an Android APK build inside WSL with only Docker installed |
| 3 | Server shell and API contract | Done. Endpoints: `/api/health/live`, `/api/health/ready`, `/api/info` | FastAPI app in `server/` managed with `uv`; liveness and readiness endpoints; health check command; Alembic with an initial migration; the version from `VERSION`; settings registry and settings encryption adapted from Pay; exported `server/openapi.json` with the protocol version | pytest passes against a real PostgreSQL container; the image runs as non-root; the exported OpenAPI document matches the committed one |
| 4 | Admin panel shell | Done | Nuxt static app in `panel/` with English and Hebrew, RTL and LTR, light and dark themes, Heebo, and the Tildeck brand; served by the server | Lint and type checks pass; screenshots of the shell in English LTR and Hebrew RTL, light and dark, at desktop and mobile widths |
| 5 | Client shell | Done. Golden images in `app/test/goldens/` replace device screenshots | Flutter app in `app/` for Windows and Android with application ID `com.tildeck.app`; English and Hebrew localization with RTL; light and dark themes; Dart API client generated from `server/openapi.json` and a call to the server's version endpoint | `flutter analyze` and tests pass; screenshots on Android in English LTR and Hebrew RTL, light and dark |
| 6 | Docker definitions | Done | Multi-stage server `Dockerfile` with a non-root final stage that includes the built panel; `docker-compose.yml`; a documented way to create `docker-compose-dev.yml` on a new machine; `.env.example` | Both services report healthy; the application process UID is not 0; no `build:` in either Compose file |
| 7 | Local workflow | Done, including `apk` (debug APK into `out/`) and `contract` (re-export the OpenAPI document and regenerate the Dart client) | `scripts/local.sh` with `build`, `up`, `up -d`, `down`, `status`, and confirmed `nuke` | Stops on the first failed build; fails clearly when `docker-compose-dev.yml` is missing; `down` then `up` preserves database data; `status` shows healthy services and the running image identity |
| 8 | Windows client script | Done: builds and launches on Windows; the rendered window was not inspected (see current truth) | `scripts/windows.ps1` builds and runs the Windows desktop client using Flutter on Windows | Builds and launches the client shell on Windows; fails clearly when Flutter or Visual Studio build tools are missing |
| 9 | Verify workflow | Done; CI runs the same commands | `scripts/verify.sh` with full and changed-area modes: shell lint and format; Python lint, format, and pytest against a real PostgreSQL container; Dart format, analyze, and tests; panel lint, type checks, and build; Android build; server image build; OpenAPI and generated-client drift check; Hebrew guard; Compose `build:` guard | A full run passes locally in WSL and in CI with the same commands; temporary containers are removed |
| 10 | Try-PR workflow | Done locally (`--ref`); fetching a real pull request waits for the repository | `scripts/try-pr.sh <number>`, `status`, `restore`; disposable worktree; rebuilds only affected areas; restarts only the server container; snapshots the development database before applying PR migrations and restores it on `restore` | The running server image matches the fresh build; the checkout is untouched; the worktree and snapshot are cleaned up |
| 11 | Release workflow | Script done and exercised against a local origin; the publish workflow is written and linted, not yet run on GitHub | `scripts/release.sh` with a dry run and an explicit target; preflight, clean synchronized `main`, a green CI for the same code, version bump, closed changelog, immutable tag; CI builds and publishes the APK, Windows package, and server image | The dry run changes nothing; no secrets printed; no tag force-push; no overwrite of a published version |
| 12 | Path-filtered CI | Done: runs on GitHub pull requests with change detection; `summary` is required on `main` | Change-detection job; area jobs for app, Windows build, server, panel, scripts, and guards; summary job; cancel superseded PR runs only; manual full run; weekly scheduled full sweep; least-privilege permissions; actions pinned by commit SHA | A docs-only PR skips build jobs and the summary job passes; a panel-only change skips app jobs |
| 13 | Dependency management | Done: lockfiles enforced by every install; Dependabot configuration validated | Committed `app/pubspec.lock`, `server/uv.lock`, and `panel/package-lock.json`; installs use them; weekly Dependabot for pub, uv, npm, GitHub Actions, and Docker, with minor and patch updates grouped | Dependabot configuration validates; CI fails on an out-of-date lockfile |
| 14 | GitHub configuration | Done: public repository with the ruleset on `main`, secret scanning, push protection, and private vulnerability reporting (verified 2026-11-22) | Organization `tildeck` created by Shlomi; repository with the approved visibility; default branch `main`; focused labels; issue templates; `SECURITY.md`; branch rules requiring the CI summary check; Dependabot and secret scanning enabled; Actions default token read-only | Settings reviewed with `gh` after creation |

Later product phases, each separately approved: security model document, local vault, SSH sessions, accounts and email, sync API, admin panel screens, SFTP.

## Product implementation plan

Approved by Shlomi on 2026-09-30: the working version is the full first-release scope. Each step is its own pull request with a green CI `summary` check, and ends with an APK and a Windows build for Shlomi to try; he judges the Android and Windows experience, which no automated check here can see.

| Order | Step | Status | Acceptance criteria | Required verification |
|---|---|---|---|---|
| 1 | Security model | Approved (2026-09-30) | `docs/security-model.md` defines keys, wrapping, records, accounts, devices, recovery, sync, and the admin panel's boundaries | Shlomi approves it |
| 2 | SSH sessions and terminal | Done in code and tests; waiting for Shlomi's try on his phone and on Windows | Connect with password or private key; sessions in tabs; host key verification with a clear changed-key warning; terminal always LTR; Android key bar (Esc, Tab, Ctrl, arrows); copy and paste | Tests against a pinned OpenSSH container; APK and Windows build tried by Shlomi |
| 3 | Local vault and hosts | Done in code and tests; waiting for Shlomi's try on Windows | Master password; hosts in groups; private keys and known host keys stored as encrypted records; auto-lock | Tests that no plaintext reaches storage; APK and Windows build |
| 4 | Accounts and email | Done. The client has used the account API since step 5 | Registration by mode, email verification, pre-login, sign-in, new-device approval, recovery, security emails, rate limits, stable error codes | Server tests against PostgreSQL and an SMTP stub |
| 5 | End-to-end sync | Done; Shlomi registered and synced through his proxy (2026-10-01) | Pull and push with versions, conflicts, and tombstones; protocol check | Two clients converge in tests; Shlomi syncs his phone and Windows through his HTTPS proxy |
| 6 | Admin panel screens | Done; Shlomi set up an administrator (2026-10-01). Invitations added | First-run setup with a one-time token, administrator TOTP, users, devices, settings with environment locks, activity log | Panel screenshots in both languages and themes |
| 7 | SFTP | Done in code and tests; waiting for Shlomi's try | Browse, upload, and download over an open session | Tests against the OpenSSH container |

### Step 2 notes (2026-09-30)

- The client opens SSH sessions in tabs (`dartssh2` 4.1.0, `xterm` 4.0.0) with password or private key authentication (Ed25519, ECDSA, RSA; passphrase-protected keys). Credentials stay in memory for the session only; saved hosts and keys come with the vault (step 3).
- Host keys: the first connection shows the SHA-256 fingerprint and asks; a trusted key connects silently; a changed key blocks with a warning, where cancel is the default and replacing the key is a deliberate action. Trusted keys live in `known_hosts.json` in the app support directory until the vault takes them over as records.
- The terminal is always LTR, uses the bundled JetBrains Mono (SIL Open Font License), copies and pastes with Ctrl+Shift+C and Ctrl+Shift+V or a right click on desktop (Ctrl+C also copies while text is selected), and on Android shows a key bar (Esc, Tab, Ctrl latch, arrows, common symbols, copy, paste).
- Verification: `scripts/verify.sh --area app` starts a throwaway OpenSSH server (`openssh` in `scripts/toolchain/Dockerfile`), generates a password and two Ed25519 keys for the run, and runs integration tests against it: password and key sign-in, a wrong password, a key that needs its passphrase and a wrong passphrase, a changed host key refused, a closed port, and an interactive shell through the terminal. The same tests pass natively on Windows against the same server. Golden images cover the connect form (both languages and themes), the terminal with the key bar, the changed host key warning, and the sync server page.
- Found and fixed while testing: a refused changed host key was reported as an authentication failure, because the library surfaces the closed transport as an authentication abort.
- Confirmed by Shlomi on Windows after the fix: typing works (2026-09-30).
- Found by Shlomi on Windows: the terminal connected but accepted no typing. xterm 4.0.0 opens its keyboard connection without a view id, which Flutter's Windows embedder rejects since 3.44 (upstream pull requests #224, #228, #231, none merged). Fixed in the vendored copy; `app/test/terminal_input_test.dart` fails without the fix. The test binding accepts the call either way, which is why the earlier end-to-end typing test could not catch it.

### Step 3 notes (2026-09-30)

- The client opens with a master password. The first start creates the vault (at least 12 characters, not one of 1,188 common long passwords from the NCSC list in SecLists, a clear no-reset warning); later starts unlock it. A wrong password says only that it is wrong.
- The vault is `vault.json` in the app support directory: the vault id, the Argon2id parameters and salt, the wrapped vault key, and one record per entry with its id, version, tombstone flag, nonce, and ciphertext. It is written atomically; nothing in it is readable without the master password.
- Saved hosts (with a group name, host, port, username, and either a saved password, a password asked at each connection, or a key), private keys, and trusted host keys are records. Host keys trusted before the vault existed are imported from the old `known_hosts.json` once, and the file is removed.
- The vault locks after 15 minutes without a key press or a touch, and from the lock button. Open sessions keep running behind the lock screen and reappear on unlock; nothing of the vault is shown or focusable while locked, and every screen or dialog opened above the vault (a host editor with a typed password, the keys list, a password prompt) closes when it locks. The last point was a bug found in review before merge; `vault_ui_test` covers it by firing the 15-minute timer with an editor open.
- Measured: one Argon2id derivation (ops 3, 64 MiB) takes about 85 ms in the Linux container and 90 ms natively on Windows on this machine; phones will be slower and are measured when Shlomi tries Android.
- Tests: the vault file contains no plaintext; a changed ciphertext, a ciphertext moved to another record, and an old ciphertext replayed under a newer version are all detected and reported without being dropped; deletions keep tombstones; host keys in the vault; the password rules; and the whole flow through the interface (create, save a host, lock, wrong password, unlock). Golden images add the hosts list, the create screen, and the unlock screen.
- Groups are a name on each host rather than records of their own (the security model says so); renaming a group means editing its hosts.
- Fixed on 2026-10-01: typing on the Android soft keyboard is neither a hardware key event nor a touch, so a long stretch of typing in a terminal did not reset the idle timer and the vault could lock mid-session. Terminal input now reports activity to the lock timer; `idle_lock_test` covers it.
- For product step 5: the local vault file is the only record of the highest version seen per record; a pull from the server must never lower a stored version.

### Step 5 notes (2026-09-30)

- The server stores encrypted records with a version per record and a revision per account: `GET /api/sync/records?since=` pulls in revision order and in pages of 1,000, and `POST /api/sync/records` accepts up to 500 changes, each only as exactly the next version, and answers the others as conflicts with the server's current record. Tombstones carry no content. Server tests cover versions, conflicts, tombstones, paging, isolation between accounts, and revoked devices against PostgreSQL.
- The vault file moved to format 2: a dirty flag per record, the pull cursor, and this device's account (server, email, device id and name, device token) sealed under the vault key. A format 1 file loads as never synced. This replaces platform secure storage for the device token; see the security model's clarification, which needs Shlomi's confirmation.
- The client syncs after unlock, two seconds after a local change, every minute while the vault is open, and on "Sync now": it pulls until it is current, then pushes every dirty record, resolving conflicts by the newer `modified_at` (an edit wins against a deletion) and pushing a local winner again in the same sync.
- The sync screen (the cloud button) connects to a server: create an account with the vault on this device, which shows the recovery key once and continues only after the user confirms saving it; or sign in. Signed in, it shows the sync status, "Sync now", a link to resend the confirmation email when the address is not confirmed, the account's devices with Approve for a waiting one and Remove for the others, and sign out. On a device without a vault, the create screen offers "I already have a sync account": sign in, wait for approval (the screen asks every five seconds and continues by itself), and the vault arrives. Since 2026-12-28 both start with the server's address, which is checked before the app asks whether to create an account or to sign in; a device without a vault can also create the account, and its vault with it; and the cloud button, also in the desktop sidebar, shows the state of the sync.
- Tests: two vaults converge through an in-memory server that follows the server's contract (`app/test/fake_sync_server.dart`): additions, edits, deletions, both directions of a conflict, an edit against a deletion, an edit made while its earlier version is on its way, a vault uploaded after local use, a damaged server record, a replayed older version, paging, and the reported problems. `sync_ui_test` runs the whole flow through the interface: register with a recovery key, a second device signs in, waits, is approved, and receives the hosts; and a signed-in device approves a waiting one. The fake is not the real server: the contract area checks the generated client against the server's OpenAPI document, but not the fake's behavior. Golden images add the sync screens (connect, signed in with a waiting device, the recovery key, waiting for approval) in English light and Hebrew dark, replacing the sync server page.
- Found and fixed while testing: after registration, the sync screen switched to the signed-in view before the recovery key could be shown, so the key was lost. The flow test covers it.
- Known leftovers: recovery and changing the master password were added on 2026-10-01 (below); forwarded client addresses are believed only from `TRUSTED_PROXIES` (2026-10-02, below).

- Added on 2026-10-01: changing the master password (the password button in the top bar; with an account, other devices are signed out unless the user keeps them) and recovery with the recovery key ("Forgot your master password?" on the unlock screen and on sign-in). Recovery checks that a vault already on the device is the account's before anything changes on the server, because it signs out every other device. A device that signs in after the password changed elsewhere takes the new wrapped key, so its own vault file opens with the new password. Found while testing: a sync requested while one ran returned at once instead of waiting for the queued run; it now waits.

### Step 6 notes (2026-10-01)

- The admin API lives under `/api/admin` and stays out of `server/openapi.json`: only the panel, served by the same server, calls it.
- First run: while no administrator exists, each server start prints a new one-time setup token to its log (`docker compose logs server`). Setup takes the token, a username, and a password of at least 12 characters, returns a new TOTP secret with an `otpauth://` address and its QR code, and creates the administrator only once a code from that secret is confirmed. After that, setup answers `setup_not_needed`.
- Sign-in takes the password and a TOTP code; a code is accepted once (the last used time step is stored) with one step of clock drift either way. Failures look the same whatever was wrong, are rate-limited per address and per username, and are logged. Sessions live on the server and end after 30 idle minutes or 12 hours; the cookie is `HttpOnly`, `Secure`, `SameSite=Strict`, limited to `/api/admin`, and every change needs the session's `X-CSRF-Token`.
- Administrators list users with metadata only (email, confirmation, created, last seen, device count, record count, storage), disable and enable an account (its devices stop syncing at once), delete it with its devices and records, and revoke a device (the user gets the same security email as when removing it themselves). Settings show where each value comes from; environment values lock their field; secret values never leave the server. The activity log pages newest first. Every administrative action is logged with the administrator's name.
- The panel has first-run setup (token, name and password, then the TOTP enrollment with a QR code and the key for manual entry), sign-in, an overview, users (a table, and cards on narrow screens), one user with its devices and the disable, enable, delete, and remove-device actions behind a confirmation, settings grouped by purpose with their origin and lock, and the activity log with paging. Every page but setup and sign-in needs a session; a server without administrators sends every page to setup. Strings are in English and Hebrew.
- Verified in a real browser against the dev server: setup with the logged token and a code computed from the enrolled key, then a setting changed from the settings page (saved, logged as an administrator action) and an invalid value refused with its message. Playwright screenshots of every page in English LTR light and Hebrew RTL dark, at 1280x800 and 390x844, including the delete confirmation and the mobile menu; users come from sample data served inside the browser, so nothing was written for them. The dev server was returned to its state before the test (no administrator, no stored setting); the activity log keeps the entries of the test, as it is append-only.
- Found and fixed in the browser: the QR code did not render, because the inline SVG had no namespace; it is now a data URI image, and no server markup reaches the page as HTML.
- Invitations (decided by Shlomi on 2026-10-01): an administrator invites an email address from the Invitations page; the code is shown once and, with email configured, sent to the address in the panel's language. Registering with it works in the invite and open modes, needs no SMTP, and confirms the address, so the new device syncs at once. The app's account form has an optional invitation code field. Server tests cover one address, one use, a wrong address, a cancelled and an expired code, and the email.
- The settings page saves with one button (after Shlomi's review): a bar appears with unsaved changes and saves them in one transaction; a refused value saves nothing and shows its reason under its field.
- Not in this step: managing further administrators.

### Step 7 notes (2026-10-01)

- A connected session has a Files button next to the tabs. It opens the server's files over SFTP on the session's own connection: no second sign-in. The browser starts in the user's home folder, lists folders first, follows links to folders, and shows sizes and dates; the path and names are LTR in both languages.
- Tapping a file downloads it. On Windows it goes straight into the Downloads folder as it arrives, never over an existing file ("name (2).ext"), with characters Windows refuses in a name replaced; on Android it goes through the system's save dialog. Upload sends one or more chosen files into the current folder and never replaces a file there; New folder creates one. Transfers show their progress and how they ended. File choosing uses `file_picker` 13.1.0 (MIT).
- Tests: `sftp_integration_test` runs against the OpenSSH container of `verify.sh --area app`: the home folder, a new folder, a 300 KB upload in chunks and its download byte for byte, an upload refused over an existing file, a missing folder, and a folder without permission. `files_ui_test` covers the screen: a folder opens, a file downloads to where the user keeps files, an upload goes to the folder. Golden images show the screen in English and Hebrew.

### Step 4 notes (2026-09-30)

- The server API for accounts and devices (`/api/account/*`, `/api/devices/*`, protocol header required): pre-login, registration, sign-in, new-device approval (from another device or by an emailed link) and claiming, device listing and revocation, verification email resend, master password change, and recovery with the recovery key. Keys and wraps are opaque base64; the server stores Argon2id hashes (`argon2-cffi`) of the authentication and recovery keys and SHA-256 hashes of every token.
- The client does not use these endpoints yet: account screens come with sync in step 5.
- Pre-login answers an unknown address with a stable salt derived from `CONFIG_ENCRYPTION_KEY`, so it does not reveal which accounts exist. Registration does reveal an address that already has an account (`email_taken`); it is rate-limited per client address.
- Registration modes: `closed` refuses; `open` needs SMTP and `PUBLIC_URL`; `invite` refuses with `registration_invite_required` until the admin panel creates invitations (step 6). Accounts without SMTP are created by an administrator (step 6).
- Emails (verification, approval, device added, device removed, password changed, recovery used) are plain text in the account's language from `server/app/locales/`. The email link pages live under `/links/`, outside the API contract; approving a device needs a button press, because mail scanners open links on their own.
- Rate limits count in memory per server process and reset on a restart.
- The security model gained a clarification of how an approved device collects its vault key (a one-time claim token held only by the pending device); the approved decisions are unchanged.
- Tests (33 in the server area): the protocol header, pre-login, registration modes, verification links (single use, expiring), sign-in failures that look the same for known and unknown addresses, a pending device that cannot collect before approval or with a wrong claim token, an approval link that approves only on the button, re-sign-in of an approved device, revocation, idle expiry, password change signing out other devices, recovery, the rate limit, Hebrew emails, no key or wrap in any email, and delivery through a real SMTP server (without TLS: STARTTLS and TLS are not exercised, because the test server has no certificate).
- Contract rules learned from the Dart generator (CI caught it: the generated client did not compile): no response unions (sign-in returns one `SigninResult` with a `status`), no `Literal` fields with a default value, and no FastAPI validation error schema. Malformed requests answer `422` with the stable `invalid_request` error body, and the contract documents that body instead.
- To try the account flow end to end later, the server needs an SMTP provider configured (in `.env` or the panel) and `PUBLIC_URL` set to the address behind the HTTPS proxy.

## Termius parity plan

Approved by Shlomi on 2026-10-01, after the proof of concept (steps 1 to 7) was tried and accepted: Tildeck takes on every capability Termius offers, built our own way (no Termius code, design, or brand). Order is ours to choose; each piece is a pull request merged on a green CI `summary` check.

| Stage | Scope | Status |
|---|---|---|
| 1 | Daily terminal work: snippets (run here, on several hosts, at session start), host tags and search, settings inherited from a group, environment variables, terminal themes and font size, search in the terminal, tab names, split view on desktop, command and connection history | Done: snippets, host tags and search, group settings, environment variables, terminal themes and font size, search in the terminal, tab names, command history (the session's commands and the server's history), connection history, autocomplete, and split view |
| 2 | Connectivity: local, remote, and dynamic (SOCKS) port forwarding, jump hosts, agent forwarding, SOCKS and HTTP proxies, Telnet, a local terminal on Windows | Done: port forwarding, jump hosts, agent forwarding, proxies, Telnet, and a local terminal on the desktop |
| 3 | Keys and sign-in: key generation (Ed25519, RSA), import and export, SSH certificates, two-factor sign-in for user accounts, biometric unlock (requested by Shlomi; security model addition first) | Done: key generation, import, export, SSH certificates, two-factor sign-in, and biometric unlock (Android biometrics; Windows Hello, which also accepts its PIN) |
| 4 | SFTP: side-by-side local and remote panes, rename, delete, permissions, drag and drop, editing a file in place | Done: rename, delete, permissions, editing in place, folders, copying between servers, and a transfer queue; side-by-side panes and drag and drop on the desktop |
| Later | Mosh, cloud imports, Ansible, serial connections, FIDO2 keys, AI autocomplete (needs a provider and a privacy decision), SAML SSO | Done: Mosh, linked AWS, DigitalOcean, Azure, and Hetzner Cloud accounts, Ansible inventories (2026-12-24), serial connections on Windows (2026-10-02), and FIDO2 keys (2026-12-25). Not started: AI autocomplete, SAML SSO |
| Parity wave 1 (2026-12-24) | The gaps that an audit of 306 documented Termius capabilities found in the shell, terminal, vault, hosts, files, and keys | Done in code and tests; see the changelog and [decisions.md](decisions.md). Cloud accounts were tried only against fakes, and Mosh was not tried through a real network change |
| Parity wave 2 (2026-12-24) | Workspaces as tabs, editable shortcuts, suggestions at the cursor, a font per host, lasting reconnection, links on Windows, files and pictures into a terminal, forms that keep what was typed, more imports, a page of session logs, and the Windows update | Done in code and tests; see the changelog and [decisions.md](decisions.md). |
| After the first release | Serial over USB on Android, a second window, a PIN lock, a widget | Not started; most need a decision by Shlomi |
| Before the first release | Teams: shared vaults and access control (Shlomi, 2026-12-26: start now). The design ([teams-design.md](teams-design.md), 2026-12-17) and the addition to the security model (2026-12-27) are approved | Done in code and tests: the server, the admin panel, and the app. Not tried on real devices |
| Not now | Several personal vaults, shared session logs | Deferred |

### Snippets (2026-10-01)

- A snippet is a vault record (name and command), so it is encrypted and syncs like a host. The Snippets page (the code button on the hosts list) adds, edits, and deletes them.
- In a connected session, the Snippets button next to the tabs runs a snippet there, or opens a session on each chosen host and runs it in each. A host can have a startup snippet that runs as soon as its shell opens. Each line is sent as typed, followed by Enter.
- A record of a type this version does not know (from a newer version, through sync) is now kept untouched and hidden instead of being reported as damaged.
- Tests: snippets and startup snippets kept encrypted in the vault; an unknown record type kept and not damaged; against the OpenSSH container, a startup snippet runs when the shell opens and a two-line snippet runs line by line. Golden images of the Snippets page in English and Hebrew.

### Hosts: tags, search, group settings, environment variables (2026-10-01)

- Hosts have tags. The hosts list has a search box that matches every typed word against the name, address, user, group, and tags.
- A group (hosts still name their group) can have settings: a username, a key, a startup snippet, and environment variables. A host takes them wherever it leaves its own field empty, and the host's own value always wins; group and host environment variables merge, host first. The settings button next to a group name edits them.
- Environment variables are requested for the shell when the session opens. The server applies only names its `AcceptEnv` setting allows; the test server in `verify.sh --area app` allows `TILDECK_*` for its test.
- Tests: search, the NAME=value format, inheritance from a group with the host's own values winning, and against the OpenSSH container a variable that reaches the shell. Golden images of the hosts list with tags and of the group settings page.

### Terminal appearance, search, and tab names (2026-10-01)

- Ten color schemes (Tildeck Dark and Light, Solarized Dark and Light, Nord, Gruvbox Dark, One Dark, Monokai, Dracula, GitHub Light, with their published palettes) and a font size from 9 to 28, on the Terminal appearance page with a live preview. Ctrl and + or - changes the size in a terminal, Ctrl and 0 restores it. Both are kept in one preferences record in the vault, so every device follows.
- Search in the terminal (the search button, or Ctrl+Shift+F): every match in the scrollback, case-insensitive, highlighted translucently; Enter and Shift+Enter or the arrows step through them, Escape closes.
- A tab can be renamed with a double click or a long press; an empty name brings back the connection.
- The top bar keeps Lock and Sync; terminal appearance, the master password, the language, and the theme moved into a More menu. A golden image caught the bar overflowing a phone's width by 35 pixels once the appearance button was added.
- The UI tests' waits now allow 20 seconds: with more test files running at once, Argon2id took longer than the old 6 seconds.

### Connection history (2026-10-01)

- Every session is written to the history when it connects or fails, and its end time when it closes: the saved host, user@host, the times, the device, and whether it failed. The records are encrypted and synced, so the history covers every device, like Termius's session logs. It keeps the newest 200.
- The hosts list shows the five most recent saved hosts for one-tap reconnecting, and the History page (the clock button) lists every connection with its length; tapping one with a saved host connects again.
- Command history is not recorded: the app cannot tell a typed command from a password typed at a prompt (`sudo`, `passwd`) whose echo the server turned off, so recording keystrokes would store and sync passwords. Shlomi chose the Termius approach instead (2026-10-01): see Autocomplete.
- Tests: a session logged on connect and closed off with its length, a failed connection, and the 200 limit. A golden image of the History page.

### Autocomplete (2026-10-01)

- As in Termius, suggestions come from the server's own history, read after connecting over a separate exec channel (bash, zsh, and fish history files) and never stored or synced here, and from the user's snippets. A server that refuses exec channels simply gets no suggestions; the session goes on.
- The line being typed is followed in memory only, to filter the suggestions, and forgotten at Enter. Anything that changes the line unseen (arrow keys, history recall, Tab completion) stops the suggestions until the next line.
- A bar above the key bar shows up to four: snippets, then commands that start with the typed text, then ones that contain it. A tap completes the line; the user still presses Enter.
- At a password prompt (sudo, su, passphrases), the bar offers the password the session signed in with; nothing typed is recorded.
- A switch on the Terminal appearance page turns suggestions off; it is on by default.
- Tests: bash, zsh, and fish history parsing; ranking with snippets; following the typed line through Backspace, Ctrl+U, Enter, arrows, and Tab; completion input; password prompt recognition. Against the OpenSSH container: the history read from the server, a line completed from it and run, and a real password prompt answered with the session's password.

### Split view (2026-10-01)

- On a screen at least 840 pixels wide with two or more sessions, the Split button shows every terminal at once, in tab order, in a grid as square as it gets (two side by side, four in two rows, five in rows of three and two, up to 16; with more, the selected one and the newest others). A click on a pane makes it the active one (its tab is selected, its border is drawn in the brand color, and the bar shows its actions); the button returns to a single view of the active one. A files tab is shown alone. (Before 2026-10-02 the split showed two sessions only.)
- Since 2026-10-04 the split view holds the terminals the user puts there, not every one open: turned on with nothing chosen, it takes the selected terminal and the newest other one; a new connection does not join it; a terminal outside it is shown alone, and selecting one inside it brings it back. Tabs in it are marked with a grid icon.
- A terminal's tab pulled down out of the bar (sideways the bar scrolls) and dropped on a terminal goes beside it, before or after as the half it is dropped on shows (mirrored in Hebrew); dropped on a terminal shown alone, the two split. A pane's handle moves it to another place the same way, and its other button takes it out of the split view (the tab stays open; if it was the active one, another pane becomes active). The drop halves let clicks through to the terminal.
- The line between two rows, or between two panes of a row, is dragged to size them (a pane at least 240 pixels wide and a row 140 high, where there is room), and double-clicked to make them even again; sizes are kept while the same layout stays.
- Test: the split view starting with two terminals, not five; tabs dropped after and before a pane; a terminal outside it shown alone and one inside bringing it back; a column line dragged (only the two beside it change), held at the smallest width, evened by a double click; a row line dragged; a pane's handle moving it; one taken out with the split view staying; a tab dropped on a terminal shown alone splitting them.

### Port forwarding (2026-10-01)

- Rules are vault records (`port_forward`), encrypted and synced like hosts. Each runs through a saved host, with that host's group settings, and opens its own connection to it, so it works with or without a terminal open.
- Local (like `ssh -L`): listens on this device and connects from the server to the destination. Remote (like `ssh -R`): listens on the server and connects from this device to the destination. Dynamic (like `ssh -D`): a SOCKS5 proxy on this device whose connections leave from the server.
- The listen address defaults to 127.0.0.1, so a rule serves only this device unless the user types another address.
- The Port forwarding page, opened from the hosts screen, turns rules on and off with a switch and shows the address and the connection count, or why a rule could not start: the host could not be reached, the port is taken, or the server refused to listen. A dropped connection turns the rule off. Running rules stop when the app closes.
- Tests: rules saved and read back; a rule added in the editor with port validation; a start failure shown. Against the OpenSSH container: a local forward reaching the server's own sshd, a remote forward answered by a service on this device, a SOCKS5 handshake and connection, and a taken port reported. The test server now allows TCP forwarding.

### Jump hosts (2026-10-01)

- A host may connect through another saved host (like `ssh -J`), set in the host editor as "Connect through". A group may set one for its hosts; a host's own choice wins, and the jump host itself connects directly. A jump host with its own jump host makes a chain.
- The connection to the target is tunneled inside the connection to the jump host (a direct-tcpip channel), so the target's address is as the jump host sees it. Each host key is checked under its own address, and closing the session closes the tunnel under it.
- The editor offers only hosts whose own chain does not lead back, so a loop cannot be chosen; one made anyway by edits on two devices ends the chain where it repeats.
- A failure at a jump host names it: "At deploy@bastion: the server rejected the username or the credentials."
- Tests: chains, group inheritance, loop-free choices, and loops ending. Against the OpenSSH container, which is its own jump host: one hop, two hops, closing both connections together, a failure at the jump host named, and a target the jump host cannot reach.

### Agent forwarding (2026-10-01)

- A switch per host, off by default, lets the server use the vault's keys while connected (like `ssh -A`), for example to pull from Git or sign in onward. The client answers the server's agent requests itself; the keys never leave the device. Keys whose passphrase is not saved are left out.
- The switch explains the risk: anyone with root on the server can use the keys during the session.
- Only the host that asks for it gets the agent, not its jump hosts.
- Session requests are pipelined, as ssh(1) sends them: a refused environment variable, agent forwarding, or pty is skipped, and only a refused shell or command fails the session. Before this, a variable outside the server's AcceptEnv failed the whole session.
- Tests: the agent offered only when chosen; a refused environment variable no longer stops the shell (fails on the old behavior). Against the OpenSSH container, which now allows agent forwarding: the server signs in to itself with nothing but the forwarded key, and without the switch it has no agent and cannot.

### Proxies (2026-10-01)

- A proxy is a vault record (`proxy`): SOCKS5 or HTTP CONNECT, with a username and password only if it asks for them. A host or a group chooses one from the host or group editor, which also adds and edits proxies; a host's own choice wins.
- The proxy is used by the hop that connects directly. Through jump hosts, that is the first one: the proxy carries the connection to it, and the rest goes inside SSH.
- The target's name goes to the proxy unresolved (SOCKS5 by name, HTTP CONNECT by authority), so names only the proxy can resolve work.
- Failures name the proxy when it is the proxy: unreachable, or a refused or missing password. A target the proxy cannot reach is reported as the target being unreachable.
- Tests: both protocols against small proxies in the test, with and without a password: relaying both ways including bytes that arrive with the handshake, a wrong or missing password, a target the proxy cannot reach, a proxy that is not there. Against the OpenSSH container: SSH through each kind with a password, a refused proxy password named, and the proxy used only for the first hop through a jump host. A proxy added from the host editor, chosen, and used to connect.

### Telnet (2026-10-01)

- A host is SSH or Telnet, chosen in the host editor (Telnet moves a default port 22 to 23). The editor warns that Telnet is not encrypted, makes the username optional, and hides what only SSH has: keys, environment variables, agent forwarding, a startup snippet. Files are offered only in SSH sessions.
- Telnet signs in inside the terminal. A saved password is offered at the device's password prompt, as in SSH sessions; nothing is typed for the user.
- The connection opens the way SSH does, so jump hosts and proxies work for Telnet too.
- The client offers its terminal type (TTYPE) and window size (NAWS, sent again on every resize), lets the server echo and suppress go-ahead, and refuses every other option, answering only on a change so negotiation cannot loop. Byte 255 is doubled and a bare CR is sent as CR NUL (RFC 854).
- `scripts/verify.sh --area app` also starts BusyBox telnetd (`telnet` in `scripts/toolchain/Dockerfile`), which gives a shell without signing in.
- Tests: negotiation against a fake server (supported and refused options, no loops, terminal type, window size with a 255 in it, a command split across reads, typing escaped, the end of the connection). Against BusyBox telnetd: a shell with the window size it was told, again after a resize, Telnet through an SSH jump host, and a closed port. BusyBox does not ask for the terminal type, so that part is covered by the fake server only.

### The phone's own look (2026-12-31)

- A phone has a flat look of its own, in the style of iOS, in all three palettes and in light and dark. `PhoneLook` (lib/ui/phone_look.dart) puts it above the navigator when the layout is the phone's, so Windows, tablets, and open foldables keep theirs. The colours and measures come from `TildeckColors.onPhone` and `LookShape.onPhone` in lib/theme.dart.
- Hosts, Connections, and Settings have a large title (`largeTitleBar`) in place of the logo. It stays in place while the list scrolls, as the search does. On a low screen, such as a phone on its side, the title is in the bar itself.
- Lists are rounded groups with an indented line between the rows (`GroupedList` and `GroupedRow` in lib/ui/grouped_list.dart). `ItemGrid` and the lists of rules, logs, and history draw themselves so on a phone, from the same widgets in both layouts: a menu that is open while a foldable opens keeps its row, so its action still runs.
- A menu is one list of entries for both layouts: `ActionMenuButton` (lib/ui/action_menu.dart) opens it as a popup in the desktop layout and as a sheet from the bottom on a phone. The menus of selected text and of a database cell stay at the finger.
- The bar above a terminal, its keys, and its messages take the colours of the terminal's theme, with its text made stronger until it is readable in all of them.
- Pages slide in from the side. Only Android's own gesture goes back, because an edge swipe of the app would meet it and the swipe between connections.
- In Hebrew a saved host is a connection and an open one is a session. The texts say server only where a server is meant.
- Tests: the phone goldens, with the settings and the menu of a host added; a menu has the same entries on a phone and on a tablet; the last action of a long menu on a low screen; only a phone has the look, also after the window changes its size.

### The phone, and motion (2026-10-04)

- On a phone, the other pages of the vault (Keys, Identities, Known hosts, Port forwarding, Snippets, and History) are in a menu that opens from the side, from the menu button at the top of the hosts. Add host and Quick connect share the width above the hosts.
- On the desktop, the side panel (a host's or a group's editor) slides in from the side and fades in over 180 ms when it opens. Hover on cards and tabs already moves in 140 ms, and pages fade between each other (phase 1).
- Phase 5, the last of design-plans/ui-polish-proposal.html.
- Tests: the phone goldens regenerated; the desktop layout tests open the panel through its entrance.

### Forms in parts, lists as cards (2026-10-04)

- The host editor is in parts, each under a small heading: General (name, group, icon and colour), Connection (protocol, address, jump host, proxy), Sign in (identity, user, password or key, agent forwarding; not for a serial line), Terminal (type, character set, startup snippet, environment), and Tags and notes. The group editor follows the same parts. Their Save (and the group's Clear) sit in a bar under the form, always in reach however long it is (`FormFooter`, `FormSectionTitle` in lib/ui/form_section.dart).
- Keys, identities, snippets, and known hosts are drawn as the hosts are (`ItemCard`, `ItemGrid` in lib/ui/item_card.dart): on the raised layer, the icon in a tile, rising under the pointer, side by side where there is room, with the hosts' margins on the desktop. An unreadable key's tile is in the danger colour.
- Phase 4 of design-plans/ui-polish-proposal.html. Next: the phone and motion.
- Tests: goldens regenerated for every editor and list; the existing editor and list tests pass against the new layout.

### A mark for every host (2026-10-04)

- Each host has a mark: its system's logo (Ubuntu, Debian, Fedora, CentOS, Red Hat, Rocky, Alma, Alpine, Arch, Manjaro, openSUSE, Mint, Kali, NixOS, Gentoo, FreeBSD, OpenBSD; Windows and macOS as plain symbols), on a colour the user chose or else the system's own. It shows on the host's card, in the phone's list, and on its tab, where the connection's state is a dot on its corner.
- The system is found the first time a host connects over SSH, on a separate exec channel (`cat /etc/os-release || uname -s || ver`), and saved with the host; nothing is typed into the shell. A server that refuses exec channels, or answers with something unknown, keeps the plain mark and is asked again next time. The editor shows the mark, eight colours (and none), and the system, which can be chosen or handed back to detection.
- Logos are path data from Simple Icons (CC0 as a project), drawn with path_parsing (flutter.dev); each logo's licence and owner is in assets/licences/system-logos.txt, which the app's licences page shows. Apple's and Raspberry Pi's are left out for their strict trademark rules.
- Host cards sit on the raised layer and rise a little, with a soft shadow, under the pointer.
- Fixed from phase 1: the phone's top bar title was drawn in the ink colour on the dark band; the app bar theme no longer sets a title style of its own, so each bar's foreground applies.
- Phase 3 of design-plans/ui-polish-proposal.html. Next: forms and panels, then the phone and motion.
- Tests: parsing os-release (ID and ID_LIKE), uname, and Windows' cmd; unknown answers; the fields round-tripping; the editor choosing a colour and handing the system back to detection; goldens with logos, a colour, and marked tabs.

### The window frame (2026-10-04)

- The desktop tabs are drawn as a browser draws them: a lower band, the shown tab in the content's colour and joined to it under a thin brand line, the others plain and lit under the pointer. A tab's close button shows on the shown tab and on the one under the pointer; long names end in an ellipsis. The actions beside the tabs share the band and are compact.
- A tab is named after its saved host ("Web 01") rather than its address; a name the user gives still wins, and an address stays left to right.
- Under each desktop terminal, a status line: the connection's state, the user and address, the protocol, the character set, the terminal type, and the size in columns and rows. On a phone the key bar takes that place.
- A disconnected terminal's banner is a bordered card with a soft shadow instead of a raised Material sheet.
- Phase 2 of design-plans/ui-polish-proposal.html. Next: host cards with an identity per host, forms and panels, the phone and motion.
- Tests: new goldens for the desktop sessions (two tabs, the status line, the banner) in English dark and Hebrew light; the shortcut and palette tests follow the new tab markup and names.

### Looks and the UI's foundations (2026-10-04)

- Shlomi asked for the app's look to be chosen in the app, not by him once. Settings, General has Look beside the theme mode: Tildeck (the brand's teal band), Midnight (one calm surface throughout, the band included, in the spirit of Termius), and Daylight (bright and open). Each comes light and dark; the light, dark, or device choice picks the side. It is kept on this device (`palette` in the device settings), like the theme mode. The terminal's color scheme stays its own choice.
- One set of foundations for every look, in `buildTheme`: a type scale a step smaller on the desktop (body 13.5, titles 14.5 to 18) than on a phone; every button the same shape (radius 8) and height (38 on the desktop, 46 on a phone), as the panel's `.btn`, the outlined one as `.btn-quiet` (a quiet border, the ink colour) instead of Material's pill; fields, segmented buttons, chips, cards, list rows, dialogs, menus, tooltips, snack bars, switches, and scroll bars themed from the same tokens; a `raised` layer for cards above the `surface` of panels and the `page` behind them, with a `shadow` colour per look; quick fades between pages.
- The language in the desktop sidebar's footer is no longer cut short in Hebrew ("Engli..."): the three icon actions beside it are compact.
- A disconnected terminal's banner puts its buttons under the text in a narrow pane (under 420 pixels), where they overflowed.
- The design proposal is design-plans/ui-polish-proposal.html (published to YAAPS); this is its phase 1. Next: the window frame (tabs in the title bar, a status bar), host cards with an identity per host, forms, and the phone.
- Tests: every golden regenerated; new ones for the main screen in Midnight and Daylight, light and dark, in both languages, and for the Look choice in Settings.
- A new installation starts with Midnight since 2026-12-25 (`_startNewDevice` in `app/lib/app.dart`); one that has a vault keeps its look.
- Midnight since 2026-12-25: `LookShape.layered` in `app/lib/theme.dart` turns on what only it has (parts separated by tone, denser desktop controls of 36 pixels, the dot of a connected host, the header of the host editor, and a short fade between sections). The other looks keep the default values, so a change to Midnight does not reach them.

### PuTTY keys (2026-10-04)

- Import a key takes a PuTTY private key file (.ppk), pasted or chosen, as well as OpenSSH and PEM keys: formats 2 and 3, as PuTTYgen writes them, unencrypted or encrypted (AES-256-CBC; format 3 with Argon2id, Argon2i, or Argon2d). RSA, Ed25519, and ECDSA keys (P-256, P-384, P-521) are taken; DSA and Ed448 are refused by name.
- The file's MAC is checked before anything is used, so a wrong passphrase is told apart from a damaged file. The key is kept in OpenSSH's own format, without a passphrase of its own: the vault, which is encrypted, holds it. Argon2 settings beyond what PuTTY writes (more than 1 GiB of memory, 1000 passes, or 16 lanes) are refused rather than run.
- Importing hosts from PuTTY's sessions or an SSH configuration brings a .ppk key that has no passphrase; one with a passphrase is listed as unreadable and added on the Keys page.
- Conversion is `lib/ssh/ppk.dart`, with pointycastle (already a dependency) for AES, SHA, HMAC, and Argon2.
- Tests: nine key files made by puttygen 0.83 for each verification run (`make_test_key_files` in `scripts/verify.sh`, `keygen` in `scripts/toolchain/Dockerfile`; none are kept in the repository), each first checked to be the format, cipher, and key derivation it stands for, then read into a key with puttygen's own fingerprint whose signature verifies; a missing and a wrong passphrase, an edited file, and a DSA key; the import dialog asking for the passphrase and saving the key; a PuTTY session's .ppk key imported with its host. Without `scripts/verify.sh`, a plain `flutter test` skips only the tests that read these files; `scripts/verify.sh` and CI require them.

### Serial connections (2026-10-02)

- On Windows, a host can be a serial port: Serial in the host editor, beside SSH and Telnet. Its address is the port's name (COM3), picked from the ports on this computer or typed, and its port number is the baud rate (115200 by default; a default 22 or 23 moves to it). The line is 8 data bits, no parity, one stop bit, no flow control, what nearly every console uses.
- A serial host has nothing to sign in with, connect through, or forward: the editor hides the username, identity, keys, jump host, proxy, agent forwarding, environment, and startup snippet, and a group's jump host does not apply to it. It is not offered as a jump host or a file server.
- A port that will not open (missing, or in use by another program) says so; a device that goes away is a drop, so automatic reconnection tries again. Android does not show the choice; a serial host synced to a phone fails to open there with the same message.
- The port is opened with the Windows API directly (`lib/ssh/serial.dart`, through `dart:ffi`): no native library to build or license. One background isolate owns it, writing what is typed and reading what arrives in turn (a read returns as soon as bytes arrive, or after 50 ms), so a slow line never blocks the window. The port is closed only after that isolate has ended. `flutter_libserialport` was tried first and dropped: its Android build no longer works with current Gradle, and the C library it builds is LGPL-3.0.
- Tests: a session against an in-memory line (the port and baud rate it opens, output shown, typing sent, closing on purpose, a device that goes away, a port that will not open), the label, and the host editor making a serial host with the SSH-only fields hidden, the group's jump host left out, and the connection target it gives. On Windows, a test lists the ports and checks that a missing one will not open; by hand, a real COM1 with nothing attached opened at 9600, took a write, closed in 13 ms and opened again. Not tried with a device that answers.

### Sign-in banner (2026-10-02)

- A server's sign-in banner (sshd's `Banner`, often a legal notice) is shown at the top of the terminal before the shell, as OpenSSH shows it. Only the server being connected to shows one; a jump host's is not shown.
- The banner is the server's text, so it is shown as text only: line breaks and tabs stay, and every other control character, escape sequences included, is dropped, so a banner cannot move the cursor, change colors, set the window title, or send the terminal commands.
- Tests: the cleaning (escape and C1 sequences dropped, line breaks kept, an empty banner shows nothing), and against the OpenSSH container, whose banner `scripts/verify.sh` sets with a color escape in it: the banner on the first line, without the color.
### Terminal type and character set per host (2026-10-02)

- A host chooses the terminal type it announces (TERM over SSH, TTYPE over Telnet, in capitals there): xterm-256color by default, or xterm, vt220, vt100, or linux, for devices that draw badly with the default. A type set elsewhere (an older record, another device) stays offered.
- A host chooses its character set: UTF-8 by default, or ISO-8859-1 (Latin-1), which older devices and consoles use. Output is read and typing is sent in it; a character Latin-1 does not have is sent as `?`.
- A serial host has the character set but no terminal type: a serial line does not negotiate one.
- Records from before have neither field and keep the defaults.
- Tests: the record with and without the fields; the connection target taking them; a Telnet session reading and writing Latin-1 and announcing vt100 when asked; against the OpenSSH container, TERM in the shell set to the host's type.

### Recent commands (2026-10-02)

- Commands, beside Snippets above an open terminal, lists the session's recent commands, newest first: those run in it, then the server's own history (read for suggestions), each once. A tap puts one on the line, completing what was typed; the user still presses Enter. Each has Save as snippet, which opens the snippet editor with the command filled in.
- A command is a line known in full when Enter is pressed (the line followed for suggestions; a line changed by Tab completion or an escape sequence is not known). What is typed while the cursor's line asks for a password is never kept. The list is in memory only, up to 200 commands per session, and ends with it.
- Tests: commands kept once each and newest last, an empty line, a password at a prompt, and a Tab-completed line left out; the session's commands before the server's; a command saved as a snippet from the list.

### Session logs (2026-10-02)

- Settings, Logs and history has the recording of session logs, off by default. Each session's output is kept encrypted with the vault, in `session_logs`: under `%LOCALAPPDATA%` on Windows, and in the app's `no_backup` folder on Android. A page lists, searches, opens, and deletes them, and they are deleted after 30 days unless the user chooses otherwise. The last log of each saved host is also a vault record, `session_log`, and syncs. The format and the keys are in the security model, *Terminal logs*; the code is in `app/lib/terminal/session_logs.dart`, `log_file.dart`, and `synced_logs.dart`, and `plain_logs.dart` converts the text files of earlier versions.
- A log is what the screen showed as plain text: colors, cursor movement, titles, and other escape sequences and control characters are left out, and lines end with a line feed. What is typed and not echoed (a password at a prompt) is not in it; everything shown is.
- A log that cannot be written does not stop the session.
- Tests: the cleaning; the file format cut or damaged at any point; keys across a lock, another vault, and a damaged vault; the conversion of plain logs; the synced log of a host between two devices.

### Workspaces (2026-10-02)

- A workspace is one tab that holds terminals side by side. Saved, it is a vault record (`workspace`: a name, the hosts and local terminals, their tab names, and the layout), encrypted and synced like hosts. Connections that are not saved hosts are left out, and the message says so.
- The hosts page lists saved workspaces above the recent hosts; opening one connects its hosts and restores the layout, and says which hosts no longer exist. Its menu renames or removes it, with Undo. The command palette finds them too.
- Tests: `workspace_tabs_test.dart`.

### Transfer queue (2026-10-02)

- A files tab runs at most two transfers at once (uploads, downloads, copies to another server); the rest wait their turn in order, shown as Waiting in the transfers list. One cancelled while waiting never starts, and the next one waiting takes the free turn. Clear finished leaves running and waiting ones.
- Tests: against the OpenSSH container, four uploads: two running and two waiting, a waiting one cancelled, the next one taking a turn freed by another cancel, and nothing partial left on the server.
### Typing in every terminal (2026-10-02)

- With two or more terminals open, a button above the terminal sends what is typed in any of them to all of them, until it is pressed again: the same command on several servers at once. While it is on, the bar says so in red, with how many terminals receive it. It turns off when fewer than two terminals are left.
- Only the user's own typing and pasting is sent: keys, text, and pastes. The terminal's replies to its program (cursor position, device attributes, mouse reports), the saved password offered at a prompt, a completion picked from the suggestions, and a snippet run with Run are not; a snippet goes to many servers with Run on hosts instead. A terminal that is not connected is skipped.
- Tests: two Telnet sessions against local servers: typing reaches the other one; a cursor position reply, the saved password, and a snippet do not; turned off, nothing does.
### Dropping files on a terminal (2026-10-02)

- On the desktop, files and folders dragged from the file manager onto a terminal are taken by it; while they are over it, it says what will happen.
- On an SSH terminal they are uploaded to the server's home folder: a files tab for that session opens there and shows each upload's progress, one after the other, never over an existing entry (the files tab's own rules). The shell's current folder is not known to the app, so the home folder is used.
- On a local terminal their paths are typed, separated by spaces, a path with a space in quotes, as other terminals do. Telnet terminals say that files can be dropped on SSH and local terminals.
- Drops come through `desktop_drop` (Apache-2.0).
- Tests: the typed paths; against the OpenSSH container, a dropped file and folder uploaded into the open folder. The drag itself (the operating system's part) is not covered by a test.

### Local terminal (2026-10-01)

- On the desktop, a terminal button on the hosts screen opens a local shell in a tab, like a session. On Windows it offers the shells it finds: PowerShell 7 (on PATH or where it installs), Windows PowerShell, Command Prompt, and WSL; elsewhere the user's login shell. Phones have none.
- The shell runs in a pseudo-terminal through `flutter_pty` (ConPTY on Windows), started in the user's home folder with the whole environment (the package alone copies only a few variables, too few for Windows shells), and resized with the terminal.
- A local shell is not a server: it stays out of the synced connection history, and offers no files or server history.
- `scripts/windows.ps1 test` runs the Windows-only tests in `app/integration_test/`, and the Windows CI job runs them after the build.
- Tests: shell detection on Windows (order, PATH and install folder, letter case, missing ones) and elsewhere; the hosts screen opening the chosen shell, and no button on a phone. On Windows over ConPTY: Windows PowerShell answering, in the home folder, at the terminal width and again after a resize, and ending on `exit`; Command Prompt seeing the whole environment.

### Keys (2026-10-01)

- The Keys page generates a key (Ed25519 by default, made with libsodium; RSA 4096 for old servers, made with pointycastle off the UI thread) or imports one, pasted or from a file. A key that cannot be read, or whose passphrase is wrong, is refused when it is saved, with a message, instead of failing later at connect time.
- Each key shows its type and SHA256 fingerprint, as `ssh-keygen -l` does. They and the public key line are read once when the key is saved and kept in the record, so the list never decrypts keys; keys saved before this are read once when the list shows them.
- Per key: copy the public key; install it on a saved host (like `ssh-copy-id`: it signs in the way that host already does and adds the line to `~/.ssh/authorized_keys` once, creating the folder and file with the modes sshd requires); export the private key to a file, protected by a passphrase in OpenSSH's own format (bcrypt and AES), to the Downloads folder on the desktop and through the save dialog on Android.
- The host editor can generate a key as well as import one.
- The public key's comment is reduced to characters that need no shell quoting, and the install command refuses a line with quotes or line breaks.
- Tests: generation, reading, fingerprints, export with and without a passphrase, refusing what is not a key, and the install command's quoting. On the Keys page: generate, copy the public key, export with a passphrase, and import from a file that needs its passphrase. Against the OpenSSH container, for Ed25519 and RSA 4096: the new key refused before, installed with the password (twice, kept once), then signing in alone; `ssh-keygen -lf` showing the same fingerprint; and `ssh-keygen -y` opening the exported file with its passphrase and refusing a wrong one.

### SSH certificates (2026-10-02)

- A key may carry an OpenSSH user certificate (its `-cert.pub` line), added from the key's menu by pasting it or from the file. A certificate that is not a user certificate, or is for another key, is refused when it is added.
- When the key signs in, the certificate is offered first and the bare key after it, so a server that does not trust the certificate's authority may still accept the key. The certificate's algorithm follows the key's signature (an RSA key, which signs with rsa-sha2-256, offers rsa-sha2-256-cert-v01).
- The Keys page shows who a certificate is for and until when, and marks an expired one.
- The test server now trusts a test authority whose key the account can sign with, and turns off OpenSSH's penalties for failed sign-ins (the tests fail some on purpose, all from one address).
- Tests: reading certificates (principals, validity, the certified key, refusing host certificates and broken ones). On the Keys page: a certificate for another key refused, the key's own kept and shown. Against the OpenSSH container, for Ed25519 and RSA 4096: a key in no authorized_keys refused alone and signing in with its certificate; a certificate for another user, and an expired one, refused.

### Files: operations and a standalone browser (2026-10-02)

- Each file or folder has a menu: download, rename (the name offered with its stem selected; never over another entry, and a name, not a path), permissions (owner, group, and others; read, write, and run; with the octal value and the ls form), copy the path, and delete.
- Deleting asks first, saying whether a folder goes with everything in it: files on a server have no undo. A folder is deleted depth first; a link is removed, never followed.
- The list shows each entry's permissions. A View menu shows or hides dotfiles (hidden by default) and sorts by name, size (largest first), or date (newest first), folders always first. Tapping the path opens a folder by path, absolute or relative.
- A host's menu opens its files directly, on a connection of their own that closes with the page: no terminal needed. A failure to connect shows the same message a session would.
- Tests: against the OpenSSH container, on a tree made by the shell: hidden files, each sort, going to a path, renaming (and refusing to replace or to take a path), permissions read back by `stat`, deleting a link without its target, and deleting a folder tree. On the page: rename with the stem selected, permissions from 644 to 664, copy the path, and delete after asking, with a cancel deleting nothing.

### Files: editing text on the server (2026-10-02)

- A file's menu offers Edit: the file opens in a monospace editor, left to right in either language, and Save writes it back over SFTP. The title marks unsaved changes, and leaving with them asks first, since they exist nowhere else.
- Saving first checks the file's size and modification time against the ones it was opened with. If someone changed it on the server meanwhile, it says so and saves only when asked to.
- Files with Windows line ends are edited with plain ones and saved with Windows ones again.
- Only UTF-8 text up to 2 MB opens: a larger file, a file with a NUL byte, or one in another encoding is refused with a message to download it instead, so nothing is mangled.
- Tests: against the OpenSSH container: a CRLF file edited and saved with its line ends, a change by someone else refused then saved over when asked, and a large, a binary, and a Latin-1 file refused. On the page: saving after a change on the server asks; leaving unsaved asks, and keeping or discarding works. Golden: the editor in both languages.

### Files: folders, several at once, and cancelling (2026-10-02)

- A running transfer has a cancel button. A cancelled or failed download leaves no partial file here, and a cancelled or failed upload leaves no partial file or folder on the server.
- On the desktop, a folder downloads with everything in it (into a new folder in Downloads, never over one that exists) and a local folder uploads into the current one (never over an existing entry). A folder transfer is one entry with the overall progress and a count of files. Links and devices are left out of a folder copy; empty folders are kept. Android's file picker has no folder access, so folders move only on the desktop.
- A long press selects; while selecting, a tap selects too. The selection is downloaded, or deleted after asking, together.
- Tests: against the OpenSSH container: a folder tree (with an empty folder) down and up again, identical, and refused over an existing folder; a download and an endless upload cancelled midway, leaving nothing behind. On the page: selecting by long press and tap, deleting the selection after asking, and cancelling a running transfer.
### Known hosts (2026-10-02)

- The Keys page opens Known hosts: every server whose key the vault trusts, with the key type and the whole fingerprint, searchable once there are more than a few. Removing one (with undo) makes the next connection ask again, as for a new server.
- Tests: the list (port 22 not written), and a removed key checked as unknown, then trusted again after undo. Golden: the page in both languages.

### Desktop layout: the shell (2026-10-02)

- From a window 600 pixels wide and 480 high (see the decision log, 2026-12-25), the app lays out as a desktop app: a fixed sidebar with the vault's sections (hosts, keys, known hosts, port forwarding, snippets, history) and the app's settings (terminal appearance, sync, master password), with lock, theme, and language at its foot. Each section opens in place, with no page over the sidebar and no way back to take; the session tabs sit above the content. The sidebar can be folded to icons, and is icons below 1000 pixels. The layout follows the window's size, not the operating system: a tablet gets it, a smaller window gets the phone layout, which is unchanged.
- Pages that closed themselves when done (the history after reconnecting, the password change after saving) now close only when they were opened over another page, so they can sit in a section.
- Tests: every section opens in place from the sidebar, the hosts list drops the buttons the sidebar has, and a narrow window keeps the phone layout. Goldens: the desktop hosts and keys sections in both languages.

### Desktop layout: hosts (2026-10-02)

- In the desktop layout, the hosts fill the window: a header with the title, search, quick connect, and add host in one row, and each group's hosts as cards in as many columns as fit (about 280 pixels each). A click connects, as on a phone; the card's menu or a right-click offers connect, files, edit, and delete; the border answers the pointer.
- Adding or editing a host, and a group's settings, open in a panel beside the grid instead of a page over it; the card being edited is marked, and the panel closes when saved or with its close button. A host deleted elsewhere closes its panel.
- With a panel open on a smaller screen, the header's search moves to its own row, and with less room still the buttons keep only their icons.
- Quick connect opens as a dialog.
- Tests: a right-click offers the host's menu; editing in the panel beside the grid, saving, and closing; group settings in the same place; quick connect as a dialog. Golden: the panel open, in both languages.

### Desktop layout: the other sections (2026-10-02)

- Every section in the desktop layout has the same header as the hosts: a large title on the page, actions at its end, no shaded bar. It is set once, as a theme around the section, so a page keeps its phone bar on a phone.
- Keys adds a key from a button in the header instead of a floating one, and asks generate or import in a small dialog instead of a sheet from the bottom; the sidebar has the known hosts, so the header does not repeat them.
- Sync on the desktop drops its dark phone bar for the section header.
- Golden: the keys section in both languages.

### Desktop layout: keys and mouse (2026-10-02)

- Shortcuts, as Windows Terminal has them (with Shift, so the shell's own Ctrl keys stay the shell's; Ctrl+W deletes a word there). They are declared once in `app/lib/settings/shortcuts.dart`, listed and changed in Settings, Keyboard shortcuts, for this device. They work in both layouts wherever the focus is, taken by a keyboard handler before the focused widget and without taking the focus (typing must reach the shell), and only while the main screen is on top.
- A tab closes on a middle click, as in a browser, and its right-click menu renames it, closes it, or closes the others.
- The sidebar has a button that opens the shortcuts in the settings.
- Test: on three real tabs, going round both ways, closing by keys, by a middle click, and the others from the menu; a new connection focusing the search; the list; and the lock.

### Desktop layout: files (2026-10-02)

- On the desktop, files open as a tab beside the terminals (from a session or from a host's menu), not as a page over the app. A tab is a terminal or files; the split view is for terminals.
- The files are a table: a toolbar with the path as steps to click (and a field to type one), up, refresh, hidden files, new folder, and upload; columns for name, size, date, and permissions, sorted by a click on their title; rows that select at a click, add with Ctrl, take a range with Shift, open at a double-click (a folder opens, a file goes to the editor), and offer their actions at a right-click. The list has a file manager's keys: Delete, F2, Enter, Backspace, Ctrl+A, and Escape. A double-click is told apart in the row itself, so a single click selects at once.
- The text editor opens over the files as a large window instead of a page.
- The files page now starts listing after its first frame: starting notifies listeners (the tab, too), which must not happen while building.
- Tests: on the desktop, selection by click, Shift, and Ctrl; F2 and Delete; sorting by a column; a double-click opening a folder; the right-click menu; and a host's files opening as a tab. Golden: the table in both languages.

### Desktop layout: two panes (2026-10-02)

- On the desktop, the files tab shows this computer beside the server, as Termius does: the same table on both sides (one component, `FileTable`, with its selection), each with its path as steps (a Windows drive as its first step). Dragging entries from one side to the other copies them: onto the server it uploads files and folders, onto this computer it downloads into the folder shown there, never over a file that is there. The selection also copies by a button, and the server's right-click menu offers both the folder shown here and the Downloads folder.
- A switch under the panes hides this computer's side; with it hidden, the toolbar takes the room back.
- Two panes share the width, so a side's name keeps to an icon (with a tooltip) and the server's upload button to its icon.
- Tests: on the desktop with a real local folder, a local file dragged onto the server's table uploads its content, a server file dragged onto the local table lands there and shows, and the local side hides. Golden: both sides in both languages.

### Security fix: what the client accepts from a server (2026-10-02)

- Key derivation settings, from a server or the vault file, are refused unless they are within what docs/security-model.md allows: Argon2id with 3 to 10 passes, 64 MiB to 1 GiB of memory, and a 16-byte salt. Before this, a hostile server (or anyone in the middle) could send weak settings, and the key that proves the master password would have become cheap to guess from offline. The refusal comes before any key is derived, so nothing is sent; the message says the server asked for settings too weak.
- A sync server address must be https. Plain http is accepted only for a server on this computer (localhost, 127.x, ::1), for development; elsewhere it is refused before any request, with a message saying why.
- Tests: weak passes, too little memory, and a short salt each refused, with prelogin the only request made; http to other hosts refused before any request, and loopback and https accepted.

### Server: sign-in limits that hold (2026-10-02)

- The server read the client address from any peer's `X-Forwarded-For` (`--forwarded-allow-ips *`), taking its first entry, which the client writes. A client could pick a new address for every attempt and escape the per-address limit. The application now reads the proxy headers itself: only from a peer in `TRUSTED_PROXIES` (bootstrap, default loopback and private networks, Docker's included, so the existing proxy keeps working unchanged), and the nearest entry that is not a trusted proxy counts. uvicorn runs with `--no-proxy-headers` so it does not rewrite the address first.
- An attempt counted against the account only after its Argon2 check failed, so attempts sent together all passed the check first. The limiter now checks and counts in one step, before the key is checked, and gives the attempt back when it succeeds. The same for administrator sign-in.
- An unknown email (sign-in, recovery) or administrator answered at once, without Argon2: the time told who exists. It is now verified against a throwaway hash.
- Tests (each fails on the old code): attempts sent at once get no more refusals than the limit and `rate_limited` after it, for accounts and for administrators; an unknown email and an unknown administrator go through Argon2 once; behind the proxy a changed first `X-Forwarded-For` entry does not reset the limit while another client has its own; a client from a public address cannot choose its address.

### Security fix: server file names on this computer (2026-10-02)

- Found by the security review: a Linux file name may hold "\\", ":" and the like, which Windows reads as separators, drives, or streams, so a hostile server could have a download, a folder download most of all, write outside its folder (into the Startup folder, for example).
- Every name from a server that becomes a local file or folder now goes through one function, `localNameFor`: separators, drive and stream marks, reserved characters, and control characters become "_", trailing dots and spaces too (Windows drops them, so "." and ".." cannot survive), and Windows device names (CON, NUL, COM1, and the like) get "_" in front. A folder download also numbers two names that end up the same, and every path is checked to stay inside its target before anything is written.
- Tests: the names and the containment check; against the OpenSSH container, a folder of hostile names downloads inside its target only; and on Windows itself, names like `..\escape.cmd` and `C:escape.cmd` land inside the folder (the same test, run on the old code, wrote outside it).

### Vault: adopting never replaces a vault (2026-10-02)

- `Vault.adopt` replaces the vault file with a synced vault and was guarded only by an `assert`, which release builds drop. A device with its own vault that locked (by the idle lock, say) while it waited for approval reached `adopt` when the approval was collected, and lost its records. `adopt` now throws over any existing vault, sign-in refuses a locked vault, and a pending device does not collect its approval while the vault is locked: collecting consumes it on the server. It waits, and collects once the vault is open, where a different vault is refused as at sign-in.
- Tests (both fail on the old code): adopting over a locked vault throws and leaves the file as it was; a device whose vault locks while it waits keeps its own vault and is refused with `DifferentVault` once unlocked.

### Server hardening: the review's low findings (2026-10-02)

- An email confirmation link opened a page that confirmed at once, so a mail scanner opening it confirmed the address. It now shows a button, as device approval already did; opening it changes nothing.
- The access log line carries the request path, and the path of an email link is its token. A filter on `uvicorn.access` replaces the token with `***`.
- Two admin sign-ins with the same TOTP code could both read the old last step and both pass. The administrator's row is now locked (`SELECT ... FOR UPDATE`) until the attempt commits.
- A disabled account's device, approved before, could still collect its token with the claim. Claiming now refuses it (`account_disabled`).
- Request bodies are capped before anything reads them: 128 KiB (1 MiB before 2026-12-30), and 16 MiB under `/api/sync/` (a declared length over the cap is refused unread; a chunked body is counted as it arrives). Since 2026-12-30 the `[`, `{`, and `,` characters of a body are capped too, those inside texts included, because they bound the memory its JSON takes: 20,000, and 300,000 under `/api/sync/`. The answer is 413 with `invalid_request`, no new error code. The client splits a push at 500 records or 8 MiB of ciphertext, whichever comes first.
- `device_idle_days` is at most 3650: more is a typo and overflows dates.
- Tests (each fails on the old code): opening a confirmation link twice leaves the address unconfirmed; a disabled account's approved device is refused; declared and chunked bodies over the cap get 413 while a sync push of the same size does not; the access log filter hides a link token; one code sent twice at once signs in once; 3651 idle days refused and 3650 kept; pushes split by count and by size.

### Biometric unlock and two-factor sign-in: designs approved (2026-10-02)

- Shlomi approved both designs on 2026-10-02; they are in docs/security-model.md ("Biometric unlock" under "The vault on a device", "Two-factor sign-in" under "Accounts and devices (server)"). Nothing is built yet.
- Biometric unlock is optional per device, off by default, and turned on in Settings > Security with the master password. A device key `BK` wraps the vault key into `wrap_bio`, kept only in the local vault file: on Android `BK` is random and released by the Keystore only after a strong biometric; on Windows it is derived from a Windows Hello signature, and Hello also accepts its PIN. The master password always remains available, and a password change, recovery, or a new Android biometric enrollment removes `wrap_bio`.
- Two-factor sign-in is optional per account, turned on in the app's Settings > Security: TOTP as for administrators, the secret encrypted with `CONFIG_ENCRYPTION_KEY`. While it is on, a code is required at sign-in on any device, at a master password change, and at recovery; a code is used once, and wrong codes count against the sign-in limits. A client without a code gets `totp_required` once the password is right.
- A lost authenticator: an administrator turns two-factor sign-in off from the admin panel, logged and emailed to the user. No backup codes in this version. The TOTP secret is readable by the server and does not change the vault's encryption.
- Open when it is built: tying the request that completes recovery to a start that passed the code, since today each recovery request proves the recovery key on its own.

### Settings in one place (2026-10-02)

- Shlomi asked for a normal settings area with everything that can be set (2026-10-02). It replaces the separate terminal appearance, sync, and master password entries: on the desktop one sidebar entry opens the groups beside their content; on a phone a list of groups opens as pages, from the bar at the bottom.
- Groups: general (language, theme), terminal look, typing and copying, connections, logs and history, security (lock after inactivity, and on Android the background lock and screenshot blocking), master password, account and sync, and keyboard shortcuts. Everything but the master password, the account, the teams, and the backup is edited together and saved with one bar, or put back; the master password and the account keep their own buttons, as actions.
- The language and theme were not remembered across launches; they are now kept per device in `settings.json` in the app support directory (since 2026-12-25, on Windows, in `%LOCALAPPDATA%`, because the support directory is in the part of the profile that Windows can carry to other computers), with the background lock and screenshot blocking. A file from another version or a damaged one falls back to the defaults. Since 2026-12-28 the settings that are not about one device, such as the language and the theme, also sync with the vault; the file keeps a copy for the time before the vault opens.
- The lock time (security model: "default 15 minutes, a user setting") is a vault preference, synced: 1, 5, 15, 30, or 60 minutes; a synced value outside these is ignored. On Android the vault also locks when the app has been in the background for the chosen time (default one minute; immediately, five minutes, or never), measured when it returns, since timers do not run in the background. Since 2026-12-25 there are also 4, 8, and 12 hours, and on Windows never, which `settings.json` keeps for that computer only. Screenshot blocking sets `FLAG_SECURE` through a small platform channel; off by default.
- Tests: device settings survive a restart and ignore bad files; a synced lock time outside the choices is ignored; changes in two groups show one bar, are put back, then saved to the device and the vault; the vault locks after the preference's time; the background lock follows the setting. Goldens: the desktop settings with an unsaved change, and the security group on a phone, in both languages.

### Two-factor sign-in (2026-10-02)

- Built as approved in docs/security-model.md, "Two-factor sign-in". The account keeps the secret encrypted with the config key, a secret being set up until a code from it is confirmed, and the last accepted time step (migration 0006). New routes: `POST /api/account/totp/start`, `/confirm`, `/disable`; `totp_code` on sign-in, password change, and both recovery steps; `totp_enabled` on the account; the error codes `totp_required`, `totp_not_enabled`, and `totp_already_enabled`.
- `totp_required` comes only after the key checked out, and gives the attempt back (the key was right); a wrong code is the step's usual refusal (`invalid_credentials`, or `recovery_failed` for recovery) and stays counted. Spending a code locks the account row first, so the same code sent twice at once works once.
- Recovery: the same code goes with both steps. The start checks it without spending it; completing checks and spends it, so completing alone, with the recovery key only, cannot skip it.
- The app asks for the code in a dialog when the server says `totp_required`, for every flow that proves the master password or the recovery key (sign-in, signing in again, the password change, recovery), and runs the request again with it. Settings, Security turns it on (a QR code drawn on the device from the otpauth address, the key as text, and a confirming code) and off (a current code).
- Admin panel: a user's page shows when two-factor sign-in is on and can turn it off, after a confirmation; the activity log records it and the user gets an email. Emails go out when it is turned on or off.
- Tests: on the server, enrollment needs a code from the new secret; sign-in, the password change, and recovery need the code, which works once; a wrong key never says whether a code is needed; devices stay signed in when it is turned on; turning it off needs a current code; an administrator turns it off. In the app, the service needs the code for all three flows; the sign-in screen asks for it and accepts a code with a space; the settings turn it on with the scanned secret and off.

### Biometric unlock (2026-10-02)

- Built as approved in docs/security-model.md, "Biometric unlock". The vault file keeps `wrap_bio`, and on Android `BK` as the Keystore encrypted it, under `biometric`; neither syncs. A new master password (here or from another device) and the recovery key remove it; so does the system reporting its key gone (a new fingerprint, a deleted Hello key), after which the user turns it on again.
- Android (`BiometricChannel.kt`): an AES-256-GCM Keystore key needing a strong biometric for every use (`setUserAuthenticationParameters(0, AUTH_BIOMETRIC_STRONG)` from Android 11, validity -1 before), invalidated by a new enrollment, in StrongBox when there is one; `BiometricPrompt` with a `CryptoObject` for both encrypting and decrypting `BK`. `MainActivity` became a `FlutterFragmentActivity`, which `BiometricPrompt` needs. New dependency `androidx.biometric:biometric:1.1.0`.
- The phone's code (2026-12-25): from Android 11 a newly created Keystore key takes `AUTH_BIOMETRIC_STRONG or AUTH_DEVICE_CREDENTIAL`, so the phone's PIN, pattern, or password releases it too. `biometric.screen_lock` in the vault file notes that kind of key; a key without it is asked for and checked by the biometric rules it was made with.
- Keys outside the vault (2026-12-25): `app/lib/ssh/signer.dart` is the one seam for a signature that is made elsewhere. Device keys are in `app/lib/vault/device_keys.dart` and `app/lib/platform/device_key_chips.dart` (`BiometricChannel.kt`, `biometric_channel.cpp`); FIDO2 security keys are in `app/lib/ssh/security_key_pair.dart` and `app/lib/platform/security_keys*.dart` (`SecurityKeyChannel.kt` with `yubikit`, and `webauthn.dll` through `dart:ffi`).
- Windows (`biometric_channel.cpp`): `KeyCredentialManager` with a Hello key named after the vault; the signature of the fixed challenge gives `BK` in Dart (BLAKE2b, then `crypto_kdf` with `tdbio001`). The WinRT calls run on a worker thread and answer on the platform thread through a window message. The window-owned Hello calls need Windows 11 24H2, so the plain ones are used; while a request is open, the runner finds the Hello dialog's window (`Credential Dialog Xaml Host`) and brings it to the front, since without an owner it can open behind the app.
- The unlock screen asks at once when biometric unlock is on and offers a button after a cancel; a failure says so and leaves the master password. It asks only while the app is in front (`resumed`): the vault locks as the app leaves, and on the way back the screen's first frame comes while the app is still `inactive`, when Android closes a prompt at once (`ERROR_CANCELED`). So it waits for `resumed`, and a prompt the system closes (`interrupted`, apart from the user's own cancel) is asked again the next time the app is in front, without an error. (Fixed 2026-10-04: until then the prompt was closed unseen, and only the master password was left.) Settings, Security has the switch where the system offers biometrics; turning it on takes the master password, then the system's check.
- Tests: for Android-like and Windows-like systems, turning it on with the master password (a wrong one refused), unlocking with it after a restart, a cancel changing nothing, a lost system key turning it off while the master password still works; a key that does not open `wrap_bio` refused; a password change removing it; turning it off deleting the system key; the unlock screen asking at once and again after a cancel; locked as the app leaves, no prompt until the app is in front (the first frame comes while inactive), then one that unlocks; a prompt the system closes asked again on return, with no error; the settings switch on with the password and off; no switch without biometrics. Native code is built (the APK in verify, the Windows release build locally), not exercised: completing a fingerprint or Windows Hello prompt needs a person.

### Identities (2026-10-02)

- As in Termius: an identity is a username with a key, a saved password, or neither (the password is asked at each connection), kept in the vault as its own record (`identity`) and synced. A host or a group chooses one (`identity_id`); the host's own choice wins over its group's, as for jump hosts and proxies.
- With an identity, it decides who signs in and how: the host's own username and credentials are not used, and the host editor hides them and says which identity signs in. A deleted identity leaves the host's own fields. Telnet hosts sign in inside the terminal and have none.
- Identities have their own page (a sidebar section on the desktop, a button beside keys on a phone) and can be created from the host editor. One in use by a host or a group is not deleted.
- Tests: the host's identity, else the group's, gives the username and the key or password; changing the identity changes the host; a deleted one leaves the host's fields; adding one in its page; one in use not deleted; the host editor hiding its credentials and saving the choice. Golden: the identities page in both languages.

### SSH sign-in questions (2026-10-02)

- A keyboard-interactive server got the saved password as the answer to every prompt, so a server asking for a one-time code (pam_google_authenticator, Duo) could never be signed in to; with a key, keyboard-interactive was not offered at all, so a server asking for a key and then a code failed too.
- Now the saved password answers only the first prompt that asks for a password (not "Verification code" or "One-time password"), once per connection: a server asking again (it refused the password) gets the user's answer instead of the same password. Every other prompt is shown to the user in a dialog with the server's own words, hidden or shown as the server asks; a cancel answers nothing. The screen that opens connections sets `SshConnector.askLogin`, so sessions, files, and forwarding all ask.
- Tests: password prompts told apart from code prompts; a password and a code in one request; a repeated password prompt asked of the user; nobody to ask, a cancel, an empty request; the dialog showing the server's words and hiding a secret prompt. Not tried against a real server with a one-time code.

### Importing hosts from an SSH configuration (2026-10-02)

- As Termius does: the hosts page imports hosts from ~/.ssh/config (or a chosen file, on a phone too). The parser follows ssh_config(5) for what it keeps: for each option the first value from the matching `Host` blocks in file order (so `Host *` gives defaults), `IdentityFile` adding up, `%h` in HostName, `=` and quotes, the first hop of ProxyJump, `none`. `Match` and `Include` are not followed, and a wildcard or negated pattern names no host.
- Each named host becomes a host; its key files are read and added as keys (a key already in the vault, by fingerprint, is reused; one that cannot be read or needs a passphrase is listed, and its host signs in with a password); a ProxyJump naming another imported host, or a saved one, becomes its jump host; with no User, ssh's default, this computer's user. Hosts already saved (same address, port, and user) are shown and left out.
- Tests: the parser on a configuration with defaults, several names per line, negation, Match, `=`, quotes, and ProxyJump forms; importing with keys read once, an unreadable key, jump hosts by alias and by a saved host's name, a key not added twice; the dialog listing hosts, leaving out a saved one, and saving the chosen.

### Re-approval for a device id in use (2026-10-02)

- From the security review, approved by Shlomi: a sign-in with `AK` and an active device's id issued a token without approval, and device ids are not secret. Now, while that device holds a working token, the sign-in makes it pending (its token stops, `device_reapproval` in the activity log) and it needs approval again; a device whose token expired from idleness still signs in again without approval. A device that was approved but has not collected its token yet also needs approval again: only the claim token of the sign-in that was approved collects it (corrected on 2026-12-17).
- Tests (the device one fails on the old code): with a live token the device waits and its old token stops, then is approved; after 91 idle days it signs in again directly. Tests that signed in again with a live device now expect the approval answer (202).

### Terminal options (2026-10-02)

- Holiday plan, wave 2. Settings, Terminal look (copying on select is in Typing and copying) adds the font (the bundled JetBrains Mono, or the system's own monospace fonts: Cascadia Mono, Consolas, Courier New on Windows, Droid Sans Mono on Android, with JetBrains Mono behind a missing one), the line height (1.0 to 1.6), the cursor (block, underline, bar), the bell (a short flash of the screen, the system's alert sound, or nothing), the lines kept above the screen for new sessions (1,000 to 50,000), and copying on select (a selection is copied once it stops changing for 300 ms).
- They are vault preferences, synced like the color scheme; `TerminalOptions.of` reads them with their defaults and ignores a value outside the choices, from another device or version. Right-click already copied a selection or pasted.
- Tests: options from the preferences, with odd values ignored; the fonts offered per system; a visual bell flashing and no bell showing nothing; the cursor and font reaching the terminal; a finished selection copied once. Golden: the terminal settings with the new options.

### Nested folders and duplicating hosts (2026-10-02)

- Asked for by Shlomi as Termius basics. A host's group is now a path: "Production/Web" is the Web folder inside Production (spaces around the slashes do not count, and the editor saves the plain form). No model change: an older version shows the whole path as one group.
- The hosts list (phone and desktop) shows the folders nested, each with its own name, the hosts in it and below it counted, and an arrow that folds it away with everything inside; a search shows matches in folded folders. Folding is per screen and not saved.
- Settings come from the host's folder and then the folders above it, for what the nearer ones leave empty (`Vault.effectiveGroup`); environment variables add up, the nearest winning. Everything that took a group's settings (username, key, identity, jump host, proxy, startup snippet, environment) uses it.
- A host's menu duplicates it: a copy with everything but its name ("Name (copy)"), opened for editing.
- Tests: paths made plain, the folder order with the folders above, folding, counting; settings taken through two levels; the list nesting and folding, a search inside a folded folder, and a duplicate opened for editing.

### Find anything (2026-10-02)

- Termius's command palette (Ctrl+K there). Here Ctrl+Shift+P, as in VS Code: Ctrl+K belongs to the shell (it deletes to the end of the line in bash), and the app's keys keep Shift so the terminal gets the plain ones. Listed among the keyboard shortcuts.
- One field finds the open tabs, the saved hosts (connecting, with the password asked when not saved), saved workspaces, every command with its keys, the settings pages, and, in a connected terminal, the snippets. Letters may be missing, except for snippets, which must match by whole parts because Enter runs them; arrows choose, Enter runs.
- Tests: matching by words; on the desktop, Ctrl+Shift+P, typing a host's name and Enter opening its tab, arrows moving the choice, and a section opening in place.

### Encrypted backup (2026-10-02)

- Holiday plan, wave 5. Settings, Backup saves the vault to one JSON file and restores from one. The file holds what the vault file holds for its records: the records still encrypted with `VK`, `vault_id`, the KDF parameters, and `wrap_pw`; never this device's sealed account (the device token) or biometric unlock, and no deleted records. It opens only with the master password the vault had when it was saved, so saving asks for that password first: someone at an unlocked device cannot take away a copy to guess at.
- Restoring opens the file with its master password (KDF settings outside the allowed range are refused before any key is derived, as from a server) and adds the entries the vault does not have, re-encrypted under this vault's key; what the vault has is never overwritten, the result says how many were added and kept. Records that do not open, or of a kind this version does not know, are left out. A file from a newer backup version is refused with a message.
- No change to docs/security-model.md: the file is the vault file's own protection, moved.
- Tests: no token, no plaintext, no deleted record in the file; a wrong password refused; another vault adding only what is new; a file that is not a backup or is newer refused; the panel saving with the master password (a wrong one saves nothing) and restoring a deleted host.

### Snippet folders (2026-10-02)

- Termius organizes snippets in folders ("packages"). A snippet has an optional `folder`; the editor offers the folders already used, and the snippets page lists them by folder, alphabetically, with those in none last. The picker in a session shows "Folder / Name". A snippet from before has none.
- Tests: the folder kept, and none for an old snippet; the page listing by folder and the editor saving one.

### Authenticated deletions (2026-10-02)

- From the security review, approved by Shlomi: a tombstone carried nothing, so the server could delete any record on every device without detection. A deletion now carries a marker, `{"deleted": true}` sealed under `VK` with the record's own associated data, so it is bound to that record and version (a marker moved from another record does not open). docs/security-model.md, "Sync", records the rule with the approval.
- A device deletes an entry it has only for a tombstone whose marker opens and says so; otherwise the entry stays and is reported among the damaged records. A tombstone for a record the device does not have is taken as it is. The rule that an edit wins against a concurrent deletion is unchanged. Tombstones from before carry no marker: a device that still has such an entry keeps it, the cost of the change.
- The server accepts a tombstone with a marker (nonce and ct together, or neither); a live record still needs both. No contract change.
- Tests: a deletion from another device arrives with its marker and deletes; a bare tombstone and one with a marker taken from another record delete nothing and are reported, a tombstone for a record never seen is taken; the vault file keeps the marker and nothing of the deleted host; the server stores a marker as sent and refuses a half one.

### Reconnecting on its own (2026-10-02)

- From the Termius research. A session tells a drop from an exit: an SSH shell that ends without an exit status or signal dropped (`ConnectProblem.disconnected`); one that exits is a normal close; one the user closes is neither.
- After a drop, or a failed attempt to come back (unreachable, timeout), the session's panel counts down and replaces the session with a new one: 2, 5, 10, 20, then every 30 seconds, until it is back or the user cancels, and at once when the network returns. The banner shows the wait and the attempt, with "Reconnect now" and "Cancel". A refused sign-in or a host key question never repeats on its own. An automatic reconnection of a tab in the background does not switch to it.
- A vault preference (Settings, Connections, "Reconnect when the connection drops"), on by default.
- Tests: against OpenSSH, killing the server's process for the connection is a drop while `exit` is not; the panel counting down and reconnecting, waiting longer after a failed attempt, and not reconnecting after an exit, a refused sign-in, a cancel, or with the preference off.

### Importing from CSV and PuTTY, exporting CSV (2026-10-02)

- Holiday plan, wave 4. The import dialog takes a chosen file as a hosts CSV when its header names a host column (a spreadsheet or another tool's CSV export: name or label, host or Hostname/IP, port, user, group or folder, tags, protocol), and as an SSH configuration otherwise; on Windows it also reads PuTTY's saved sessions (`reg query HKCU\Software\SimonTatham\PuTTY\Sessions /s`: names decoded, "user@host" split, Default Settings and serial lines left out, a key file listed; a .ppk key without a passphrase comes in with its host, one with a passphrase is added on the Keys page).
- The same list, choices, and saving serve every source; a CSV row brings its folder, tags, and Telnet, and the same name twice gets a number. The dialog exports the vault's hosts as CSV (name, host, port, user, folder, tags, protocol), never passwords, keys, or identities.
- Tests: CSV quoting; other tools' headers, a row without a host, duplicate names; an export read back the same without its password; PuTTY's registry output.

### Importing from MobaXterm (2026-10-02)

- A chosen file with MobaXterm's sessions (its exported .mxtsessions file, or MobaXterm.ini) is recognized by its [Bookmarks] sections and session lines, before the CSV and SSH configuration checks. Its SSH and Telnet sessions are listed with their address, port, user, and folder (SubRep, where `Production\Web` becomes the nested folder `Production/Web`); other kinds (RDP, VNC, FTP, serial and so on) are left out, and the same name twice gets a number.
- Key files are not brought: MobaXterm's paths point into its own profile (`_ProfileDir_`), so keys are added on the Keys page.
- The format was written from MobaXterm's session lines (`name=#icon#type%host%port%user%...`, type 0 for SSH and 1 for Telnet), not taken from a published specification.
- Tests: a sessions file with SSH and Telnet sessions in folders, an RDP session, a repeated name, and other formats not taken for MobaXterm's. Not tried with a file exported by MobaXterm itself.

### Copying between servers (2026-10-02)

- Holiday plan, wave 3 (SFTP between two servers). Termius shows two servers side by side; here the files page offers "Copy to another server" on an entry and on a selection (the right-click menu on the desktop, the entry's menu on a phone): the user picks a saved SSH host, which opens on a connection of its own, and a folder there (its home by default), and the entries are streamed through this device.
- `FileBrowser.copyTo` walks folders as the folder download does (links and devices left out), never writes over an entry the target has, counts files and bytes in the transfer list (a new direction, shown with its own icon), and removes the partial copy from the target on failure or cancel.
- Tests: against OpenSSH, with two connections as the two servers, a folder copied whole with an empty folder inside, a second copy refused, and a large file cancelled on its way leaving nothing behind.

### Host notes and opening a folder (2026-10-02)

- Holiday plan (host notes) and the Termius research (open a group at once). A host has free-text notes (up to 4000 characters), edited in the host editor, shown as their first line on the desktop card with the whole text on hover, and matched by the hosts search. A host from before has none.
- Every folder header has "Open all": each host in the folder and in the folders inside it connects in a tab of its own, one after another (a password is asked for where it is not saved); more than five only after a confirmation.
- Tests: notes kept, searched, and empty on an old host; a folder opening its own hosts and those of the folder inside it, not the others.

### A server that goes back (2026-10-02)

- From the security review, approved by Shlomi: a server answering a change with "never had it" or an older version made the device re-encrypt its change for that version, so a server could bring back old versions it had kept. Each stored record now knows whether the server has had it (`synced`: accepted from this device or pulled; files from before derive it from `dirty` and the version, and a format 1 file was never synced). For such a record, those answers are not followed: the change waits, `SyncProblem.serverBehind` says the server has older data, and the account page offers "Upload this device's copy" after a confirmation that explains when to do it. A first upload is unchanged.
- Tests: a restored server is reported and keeps its old version until the user uploads again, then takes the change and another device gets it; a server saying it never had an accepted record is reported. The old test that took a restored server's word now checks the report instead.

### Keyword highlighting (2026-10-02)

- Holiday plan, wave 2 (Termius has it since 7.50). Words in the output stand out on a translucent background: errors in red, warnings in amber, successes in green, matched as whole words in any case, as written (not as patterns). The default lists are in `KeywordRules`; Settings, Terminal look turns it off or edits each list (comma-separated), synced as vault preferences.
- `KeywordHighlighter` scans the lines on the screen and a screen above it shortly after output arrives, marks a line again only when its text changed, and releases the oldest marks past 2000 lines, so long output stays cheap. Search highlights are separate and unchanged.
- Tests: whole words, case, colors, words with symbols taken as written; the preferences choosing the words or turning it off; new output marked once, a changed line marked again, everything released with the terminal. Goldens: the terminal with the defaults, the settings.

### Snippet variables (2026-10-02)

- Holiday plan, wave 2. `{{name}}` in a snippet's command (letters, digits, `_`, `.`, `-`) is a value asked for when the snippet runs: a dialog shows the command and a field per variable, each once, offering the values typed last for that snippet (in memory, for this run of the app). Run on several hosts, it asks once and sends the same command to each. A startup snippet runs without asking, its variables as written; the editor's help says so. Cancelling runs nothing.
- Tests: variables found once each in order, filled in, one without a value left as written; the dialog asking, offering the last value, and a cancel running nothing; a snippet without variables run as it is.

### Parity wave: what replaced earlier notes (2026-12-24)

- Mosh is implemented in `app/lib/mosh`: the SSP transport, AES-128-OCB, and prediction. SSH starts `mosh-server`; the terminal then runs over UDP. The app's tests run against `mosh-server` 1.4 on the test SSH server.
- The local terminal uses a patched copy of `flutter_pty` in `app/third_party/flutter_pty` (see its `PATCHES.md`), as the terminal uses a patched `xterm`.
- The commands of saved hosts are kept in the vault (encrypted, one entry per host and device), unlike the first version of command history and autocomplete, which stored nothing.
- A dropped session comes back in the same terminal. Its connection log lists every step.
- Transfers belong to the app and not to a files tab. They go on when the tab closes or the vault locks.
- Moving to another sync server, signing in again, and uploading after a restored server compare entries by their last edit, so a newer edit is never replaced by an older one. After a server restore, two devices that changed the same entry to the same version still settle only when one of them uploads its copy: comparing pulled entries by edit time would change the security model and needs Shlomi's approval.
- A server restore is noticed at sign-in, at unlock, and during sync, except when other devices have pushed the server's revision past this device's position before it checks. Closing that needs the account's revision in every pull answer.

### The title bar on Windows (2026-12-27)

- `app/windows/runner/title_bar.cpp` removes the caption from the window and keeps its frame, so the shadow, the borders, and snapping stay those of Windows. It answers for the top border and the maximize button, and carries out what the app asks for: moving, minimizing, maximizing, closing, and the window's menu.
- `WindowFrame` (`app/lib/ui/window_frame.dart`) is around the whole app on Windows. It draws the three buttons above every page, dialog, and the lock screen, and gives pages the height of the bar as top padding, as a phone's status bar does. The tabs and the sidebar use that height themselves.
- Everything in the height of the bar moves the window, except what is inside a `TitleBarControl`. A new button there needs one.
- Tests: `app/test/window_frame_test.dart`, and goldens of the hosts, the tabs, and the lock screen.

## Required workflow contracts

The four Bash scripts run in WSL with `#!/usr/bin/env bash`, LF line endings, and executable file modes. Each resolves the repository root from its own location.

**Windows exception.** Flutter can build the Windows desktop client only on Windows. At Shlomi's request, `scripts/windows.ps1` builds and runs it locally, and CI builds it on a Windows runner. This is the only non-Bash script. It also needs Go and GCC, for the SQL Server driver.

- **`scripts/local.sh`** manages the development stack (`server` and `postgres`) through `docker-compose-dev.yml` only. It builds the panel and the server development image explicitly before changing the running stack, and can build a debug Android APK. It removes development data only through the confirmed `nuke` operation.
- **`scripts/verify.sh`** is the single entry point used locally, in CI, and by release. It supports a full sweep and a changed-area mode.
- **`scripts/try-pr.sh`** tests a pull request in a disposable worktree. For server or panel changes it rebuilds and restarts only the server against the existing development database, after taking a database snapshot. For client changes it builds an APK and reports its path. It never merges, pushes, or edits the user's checkout. A pull request from a fork (or one whose origin `gh` cannot tell) is refused unless `--trust-fork` is passed, because its code runs with the development secrets and data; with it, the APK builds with separate cache volumes (`FLUTTER_CACHE`).
- **`scripts/release.sh`** prepares the release commit and immutable tag and requires an explicit target. It runs no tests: it stops unless CI passed on the same code. Publication happens in the tagged CI run. Merge and release stay separate.

## Implementation decisions

Recorded during the foundation implementation, on 2026-09-28.

- **One image builds the panel.** The panel has no Dockerfile of its own. `server/Dockerfile` builds it from a named build context (`--build-context panel=./panel`) in the stages `panel-deps`, `panel-source`, `panel-check` (lint and type checks), and `panel-build`; the `runtime` stage copies `/panel/.output/public` to `/app/panel`. The panel provides the npm scripts `lint`, `typecheck`, and `generate`, and a committed `package-lock.json`.
- **Panel serving.** `server/app/panel.py` serves the static panel for GET and HEAD with a single-page-app fallback; `/api` and `/api/*` never fall back. Hashed assets under `/_nuxt/` are cached as immutable, everything else is revalidated.
- **Health endpoints.** `/api/health/live`, `/api/health/ready` (the image health check; includes the database), and `/api/info` (name, version, protocol version, and who can create an account: `closed`, `invite`, or `open`).
- **PostgreSQL 18.** `postgres:18`, digest resolved on 2026-09-28. PostgreSQL 18 images keep their data under `/var/lib/postgresql` (a versioned subdirectory), so both Compose files mount there, not at `/var/lib/postgresql/data`.
- **Development Compose template.** `docs/development/docker-compose-dev.example.yml` is copied by each developer to the ignored root `docker-compose-dev.yml`. It publishes the server on `127.0.0.1:8280` (8280 keeps it clear of Pay's development ports) and keeps the database in the named volume `tildeck-db-data`.
- **Production Compose.** No reverse proxy is bundled (TLS termination is still deferred). The server is published on `TILDECK_BIND:TILDECK_PORT`, defaulting to `127.0.0.1:8080` for a proxy on the same host. `APP_ENV` is forced to `production` in the file. The server runs with a read-only root filesystem and no capabilities; PostgreSQL gets back only the five capabilities its entrypoint needs.
- **Runtime UID check.** `scripts/local.sh` checks the UID of the container's PID 1 (from `/proc/1/status`), not the user of a `docker exec` session, which is root in the PostgreSQL image even though the database runs as `postgres`.
- **Panel lockfile.** The first `panel/package-lock.json` was seeded from Pay's lock (the same dependency set) because a fresh resolution on 2026-09-28 fails: vite 8.3 requires esbuild 0.27 or later as an optional peer, while `@intlify/bundle-utils` (through `@nuxtjs/i18n`) pins esbuild 0.25. Dependabot will hit the same conflict until `@nuxtjs/i18n` catches up.
- **Panel language.** English is the default and the fallback; the browser language is detected once and stored in the `tildeck_lang` cookie. The language switch shows the other language's own name, read from that language's locale file, so Hebrew text stays inside the allowed locale files.
- **Other pinned images, resolved for later deliverables:** `koalaman/shellcheck:v0.11.0@sha256:61862eba1fcf09a484ebcc6feea46f1782532571a34ed51fedf90dd25f925a8d`, `mvdan/shfmt:v3.12.0@sha256:307d265ffd25ce832899ae17c93ed5062fc3375c514bba8f52cbf52792735c4d`.
- **Dart API client.** Generated by OpenAPI Generator (`openapitools/openapi-generator-cli` v7.25.0, generator `dart`) into the path package `app/packages/tildeck_api`, which the app depends on. The generator's ignore file in that package drops its CI and README boilerplate. It handles the OpenAPI 3.1 document (typed models, enums for the stable error codes); a connection failure surfaces as an `ApiException` with an inner cause.
- **Toolchain pins.** `scripts/toolchain/Dockerfile` is never built. `scripts/lib/common.sh` reads its `FROM` lines by stage name so every script and CI job uses the same image, and it is a Dockerfile so Dependabot updates it. The Flutter container keeps pub, Gradle, NDK, and CMake caches in named volumes (`tildeck-pub-cache`, `tildeck-gradle-cache`, `tildeck-android-ndk`, `tildeck-android-cmake`); without them every Android build downloads the NDK again (8.5 minutes instead of 3.5). It gets Go from the pinned Go image through a volume named after the image's digest (`tildeck-go-...`).
- **Client screenshots.** No Android emulator runs in WSL. Flutter golden tests render the shell on a 412x915 phone in English LTR and Hebrew RTL, light and dark, with the bundled font, and the committed images in `app/test/goldens/` are the reviewable screenshots.
- **Client font.** Heebo (SIL Open Font License, `app/assets/fonts/OFL.txt`) is bundled as static 400, 500, 700, and 800 instances cut from the Google Fonts variable font with fonttools, so Hebrew renders the same on every device and in tests. Material's default letter spacing is removed because it pulls Hebrew letters apart.
- **Client localization.** `flutter gen-l10n` output (`app/lib/l10n/app_localizations*.dart`) is generated on every pub get and build and is not committed; it would also carry Hebrew outside the allowed locale file. The language switch shows the other language's own name from its own ARB file.
- **Android identity.** `com.tildeck.app`, label `Tildeck`. The INTERNET permission is declared in the main manifest, because only debug builds get it from the debug manifest.
- **Verify areas.** `server`, `panel`, `image`, `app`, `contract`, and `guards`. Guards cover locale parity, Hebrew only in the Hebrew locale files, Unicode dashes in prose, `build:` in Compose files, tracked secrets and machine-local files, the root file inventory, LF line endings, executable modes, shellcheck, and shfmt. The text guard is `scripts/check-text.py` (stdlib only); it reads the tracked file list from `git ls-files` on the host, so its container needs no Git.
- **CI shape.** `ci.yml` runs on pull requests (changed areas only, guards always), weekly, and manually (all areas plus dependency audits with pip-audit and npm audit). It asks `scripts/verify.sh --changed --print-areas` which areas a change touches, so the path mapping lives in one place; a matrix calls the reusable `verify-area.yml` per area, and when the app changes, `windows-build.yml` builds the Windows client with `scripts/windows.ps1` and the `windows-test` job tests it, side by side. The app area runs as parts side by side: `app-code` (format and analyze), `app-apk`, and `app-tests` in as many shares of the test files as `APP_TEST_SHARDS` in `scripts/verify.sh` says, evened out by the times of the slowest files in `APP_SLOW_TESTS`. No job that a pull request or a release waits for may run longer than 10 minutes (`timeout-minutes`); when the shares get close to it, raise `APP_TEST_SHARDS`. The APK build restores the NDK, CMake, and Gradle files from a cache that `android-cache.yml` keeps on `main`. `summary` is the single required check. Superseded pull request runs are cancelled; scheduled and manual runs never are. Actions are pinned by commit SHA (verified against their tags on 2026-09-30).
- **Publish shape.** A `vX.Y.Z` tag that matches `VERSION` builds the APK and, beside it, builds, packages, installs, and starts the Windows client. It repeats no tests, because `scripts/release.sh` creates the tag only when CI passed on the same code. Only when both builds have passed does it push `ghcr.io/tildeck/tildeck-server:X.Y.Z` and `ghcr.io/tildeck/tildeck-agent:X.Y.Z` with provenance and an SBOM, and sign the APK (release key from the `release` environment, in a job that builds nothing). It then creates a draft GitHub Release from the version's CHANGELOG section, attaches the APK, the Windows zip, and the Windows installer, and publishes it. An already published release stops the run.
- **Test versions.** `test-version.yml`, started by hand on `main` or on the branch of an open pull request, builds the APK and the Windows package, writes the version `X.Y.Z-beta.N` or `X.Y.Z-pr<number>.N` into `VERSION` and `app/pubspec.yaml` of the build, and signs the APK in a job that builds nothing. A version from `main` becomes a GitHub Pre-release, which `releases/latest` never returns, so the app and the server do not offer it. A version from a pull request stays an artifact of the run. `AGENTS.md` has the steps.
- **Lockfiles.** Every install fails on a lockfile that no longer matches its manifest: `uv sync --locked` in `server/Dockerfile` (`--frozen` would not check), `npm ci`, and `flutter pub get --enforce-lockfile`. The uv cooldown is stored in `uv.lock` as a span (`P7D`), so `--locked` does not expire with time.
- **CI runners.** The repository is public, so CI uses GitHub-hosted runners (`ubuntu-latest`, and `windows-latest` for the Windows client).
- **Line endings.** The repository-local `core.autocrlf` is `false` and `core.eol` is `lf` (with `* text=auto`, the default native `core.eol` would still check files out as CRLF on Windows), so files on disk stay LF for Linux containers. `.gitattributes` forces CRLF only for `*.ps1`.

## Known unknowns and blockers

| Question or blocker | Why it matters | Evidence or decision needed | Owner |
|---|---|---|---|
| Windows package format | Release artifacts and install experience | Zip, MSIX, or installer; unsigned in every case. The publish workflow ships a zip until this is decided | Shlomi, before the first release |
| Android release signing | A release APK must be signed with a stable key forever | Create the keystore and keep its backup outside the repository; store it in the `release` environment secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. The publish workflow fails clearly without them | Shlomi, before the first release |
| `xterm` maintenance | The terminal is the core of the client | The risk materialized on 2026-09-30: typing did nothing on Windows, a known xterm 4.0.0 bug with Flutter 3.44 whose fixes upstream never merged. The app now uses a patched copy in `app/third_party/xterm` (see its `PATCHES.md`). Return to the published package when upstream releases the fix, or keep maintaining the copy | Ongoing |

## Ready-for-implementation criteria

- Shlomi approves this plan.
- Local `git init` and local commits are approved as part of starting the foundation task.
- Any GitHub action (repository creation, settings, first push) is authorized separately.

## Handoff to foundation implementation

**First task:** implement deliverables 1 through 13 in order, locally.

**Permitted scope:** repository baseline, toolchain containers, the minimal server, API contract, panel, and client shells described above, Docker definitions, the workflow scripts, CI workflows, and Dependabot configuration. Update `README.md`, `AGENTS.md`, and this document as items become real, with their verification evidence.

**Out of scope:** any product feature (vault, SSH, terminal, accounts, email, sync API, panel screens beyond the shell, SFTP), the cryptography implementation, GitHub organization or repository creation, pushing, and releasing.

**Stopping point:** `scripts/verify.sh` passes a full run in WSL; `scripts/local.sh up` brings both containers to healthy with non-root runtime identities and serves the panel shell; `scripts/windows.ps1` launches the client shell; the panel and Android screenshots are inspected; CI workflows are written and validated locally where possible. Then stop and report before deliverable 14, which needs Shlomi's authorization.
