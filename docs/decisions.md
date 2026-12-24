# Decision log

Decisions taken while finishing Tildeck, newest section last. Each entry says what was decided, why, and who decided. **Shlomi** marks what he asked for or approved in his own words; **Agent** marks a choice made under the authority he gave on 2026-12-24, which he can reverse.

## Mandate (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| The Windows and Android clients match Termius capability for capability, self-hosted | The product he wants to use | Shlomi |
| The project is taken to completion without waiting for him at each step | He is busy with other work and gave full authority | Shlomi |
| Reaching machines without joining a VPN is added at the end, after parity | He asked for it last | Shlomi |
| Decisions are recorded in this file as they are made | He asked for a written record | Shlomi |

## Working method (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Deploying to a production host waits for his approval of the exact version and host | His standing rule for every project: a general mandate does not count as deployment approval | Agent |
| Parity is judged from the code and a running app, not from the changelog | He says the product is far from ready while the plan calls it done, so the plan's status is not trusted | Agent |
| Windows builds come from the GitHub Windows runner | This computer has no Flutter or C++ build tools, and installing the C++ tools needs an administrator prompt he would have to answer | Agent |

## Release packaging (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| The Windows release is an Inno Setup installer for the current user, plus the zip | It installs without administrator rights, adds a Start menu entry, updates in place, and costs nothing. MSIX needs a paid certificate to install by double click | Agent |
| The installer and app are not signed | Zero cost is an approved constraint. Windows SmartScreen shows a warning on first run | Agent |
| The Android release key was created on 2026-12-24 (RSA 4096, SHA-256 fingerprint starting `31:CA:17:F2`) and stored in the `release` environment | Every future update must be signed with the same key. Its only other copy is in the owner's user profile, and he must back it up | Agent |
| The app icon is the mark already used in the product: a tilde on a dark teal tile | It was the only mark merged; the other prototypes stay on `prototype/logo` | Agent |

## Android connections (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Open sessions and forwards run under a foreground service with a notification | Without one, Android ends the app and its connections soon after it leaves the screen. Termius does the same | Agent |
| The service type is `specialUse` | `dataSync` is limited to six hours a day from Android 15, which would cut long sessions | Agent |
| Swiping the app away closes its connections | The terminals live in the app's window; keeping connections nobody can see would surprise | Agent |
| Notification permission is asked for after the first connection works | Asking earlier covered the server key question | Agent |

## Checks (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| CI installs the Windows package on a real Windows machine, starts the app, keeps a picture of its window, and uninstalls it | The development computer cannot build the Windows app, and a package that builds can still fail to start | Agent |
| Termius parity is built from an audit of 306 documented capabilities, in waves, most useful to a daily user first | One list to build from and to check against | Agent |
| Mosh is written for Tildeck from the published paper, the RFC for its cipher, and permissively licensed implementations | No Dart implementation exists, and Mosh itself is GPL, which Tildeck's Apache licence cannot take code from | Agent |

## Account actions on the server (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| The additions to the security model for the account actions are approved, and the server's account actions merge | He approved both on 2026-12-24, in answer to the request for this pull request | Shlomi |
| A deleted account can be restored for 7 days, a setting | A stolen password or a mistake must not cost the data at once | Agent |
| The recovery key takes a deletion back | It can already take over a live account, so refusing it here would only lock out the owner | Agent |
| An address change never says that the new address has an account | Any signed-in user could otherwise look up who has one | Agent |
| Requiring two-factor sign-in gives signed-in devices a grace the operator sets | Turning it on must not cut everyone off at that moment | Agent |
| The check for a newer server release is off by default and sends no version | GitHub sees the server's address, so the operator chooses | Agent |
| An operator who lost the administrator sign-in resets it with a command on the server | Whoever can run it already controls the database, and there was no way back in | Agent |
| Database updates from 0007 on cannot be undone by a command; going back means restoring the backup that the upgrade makes | Undoing one would drop dates and links and shorten the activity log, which is append-only | Agent |
| An answer to an upload carries about 8 MiB of refused entries, and the rest is sent again | One device could end the server by running it out of memory, and the app already repeats what was not answered | Agent |
| Losing `CONFIG_ENCRYPTION_KEY` has a documented way back that turns off two-factor sign-in for every user | The key cannot be recovered, and otherwise the server never starts again | Agent |
| Sign-in limits and the setup token stay in memory, so a deployment is one server container with one process | Simplest design that fits a personal or team server | Agent |
