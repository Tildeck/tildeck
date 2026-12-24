# Changelog

All notable changes to Tildeck are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

### Added

- On a phone, a bar at the bottom for Hosts, Connections, and Settings. Connections lists every open terminal, files tab, and running forward with its state, to open or close.
- On a phone, a session fills the screen under one slim bar: back, the session's name, the snippets, and a menu. Tapping the name lists the open sessions, and a swipe on it goes to the next one.
- Files on a phone stay open like a terminal, so you can go elsewhere and come back to the same folder and transfers.
- Tabs can be dragged into another order, duplicated, reconnected, and all others closed, from a right-click or a long press; a + button opens a new connection, and Ctrl+Alt+1 to 9 go to a tab.
- A tab, or a line in Connections, shows when a session has new output and when it waits for your answer, such as a password.
- Closing a tab or the window while a connection is open asks first, until you choose not to be asked again; Settings, Terminal turns it back on.
- A welcoming first screen with three ways to begin (start here, sign in to an account, restore a backup), a hint of how strong the master password is with a button to show it, and then optional first steps: biometric unlock, importing hosts, and the first host.
- Signing in to an account on a device that already has another vault: add this device's entries to the account's vault, or use only the account's.
- Erase this device's vault and start over, from the lock screen or Settings, Security, after typing a word; it says what is lost and what stays on the server.
- Settings, About: the version, the project page, the licences, and a check for a newer release, by hand or once a day (nothing is sent but the request).
- Sign out all other devices of the account at once, in Settings, Account and sync.
- On Windows, starting Tildeck again brings its open window to the front, and the window opens where and how it was closed.
- Import from more places, on the phone too: known servers and key files of `~/.ssh`, files its configuration includes, exported PuTTY sessions (.reg) with their tunnels and proxies, SecureCRT (.xml), and MobaXterm backups without a password.
- CSV imports with semicolons or tabs, passwords after asking, and a template to fill in, with a short guide for moving from Termius.
- A known server can be added as a host.
- Select several hosts (Ctrl, Shift, and Ctrl+A on the desktop, a long press on the phone), then connect, move, tag, set a key or identity, duplicate, or delete them together, with an undo; and drag hosts onto a group on the desktop.
- Hosts sorted by name, last use, or date added, and shown as a grid or a list on the desktop, remembered on every device.
- Groups of their own: create an empty one, rename or move one with everything in it, and delete one, choosing what happens to its hosts; groups and tags are suggested while typing.
- Tags: click one to see only the hosts that have it, choose several, and rename or delete a tag on every host.
- Type an address, such as `ssh user@host -p 2222`, `user@host:port`, or `telnet host`, in the hosts search or the command palette to connect at once.
- Quick connect with a saved key, a pasted PuTTY key, an identity, a jump host, or a proxy, and with an offer to save the host after it connects.
- Several jump hosts in order for a host or a group.
- Telnet beside SSH on one host, with its own port, username, and password, and a choice of which one opens.
- Groups can set a port and a password, and the editors show what a host takes from its group; a host can refuse its group's jump host, proxy, or startup snippet.
- Copy a host as an ssh command or as an ssh:// link.
- On Android, connections stay open while another app is in front, with a notification that names them and can disconnect them all.
- A Windows installer for the current user, without administrator rights, beside the zip; both include the Visual C++ runtime the app needs.
- Tildeck's own app icon on Windows and Android.
- On a phone, the hosts page names its other pages (keys, identities, snippets, history, forwarding) instead of showing bare icons; on the desktop, the editor panel slides in.
- The host and group editors in short parts under headings, with Save always in reach; keys, identities, snippets, and known hosts as cards, like the hosts.
- A mark for every host: its system's logo, found on the first SSH connection or chosen, on a colour of your choice; on its card, in the list, and on its tab.
- Desktop tabs drawn as in a browser, named after the saved host, and a status line under each terminal (state, address, protocol, character set, terminal type, size).
- Choose the app's look in Settings, General: Tildeck, Midnight, or Daylight, each light and dark; and a more polished, consistent UI underneath (type scale, one button family, fields, menus, dialogs).
- The split view holds only the terminals put there: a tab dragged onto a terminal goes beside it, on the side it is dropped, and a pane can be moved or taken out. New connections no longer join it.
- Split view panes are sized by dragging the lines between them (a double click evens them), and swapped by dragging a pane's handle onto another.
- Import PuTTY keys (.ppk, formats 2 and 3, with or without a passphrase), pasted or from a file; PuTTY sessions bring their unprotected .ppk keys too.
- Transfers queue: at most two run at once in a files tab, the rest wait their turn and can be cancelled while waiting.
- Keyword highlighting in the terminal: errors, warnings, and successes stand out in the output, with the words editable in Settings, Terminal.
- Snippet variables: {{name}} in a snippet is asked for when it runs, here or on several hosts at once.
- Serial connections on the desktop: a host can be a serial port (COM3, /dev/ttyUSB0) at a baud rate, picked from the ports on this computer, for routers, switches, and boards with a console.
- Serial connections on Windows: a host can be a serial port (COM3) at a baud rate, picked from the ports on this computer, for routers, switches, and boards with a console.
- Import hosts from MobaXterm's sessions (an exported .mxtsessions file or MobaXterm.ini), with their folders.
- A server's sign-in banner shows at the top of the terminal, as text only.
- Per host: the terminal type it announces (xterm-256color, xterm, vt220, vt100, linux) and its character set (UTF-8 or Latin-1), for older devices.
- Commands: a terminal's recent commands, this session's and the server's history, to run again or save as a snippet.
- Session logs on the desktop: each session's output saved as plain text in Documents\Tildeck\logs, turned on in Settings, Terminal.
- Workspaces: save the open tabs' hosts under a name, from a tab's menu, and open them all again from the hosts page or the command palette.
- Type in every open terminal at once, from a button above the terminal; only what the user types or pastes is sent.
- Split view shows every open terminal at once, up to 16, in a grid.
- Drop files on a terminal: on SSH they upload to the server's home folder, shown in a files tab; on a local terminal their paths are typed.
- Sessions reconnect on their own when the connection drops: a few times, each after a longer wait, counted down with a cancel; on by default, in Settings, Terminal.
- Import hosts from a CSV (a spreadsheet or another tool's export) or from PuTTY's saved sessions on Windows, and export the hosts as CSV, without passwords or keys.
- Files: copy files and folders from one server to another saved server, through this device, from an entry's menu.
- Host notes, shown on the host and found by search; and opening every host in a folder at once.
- Terminal settings: the font (JetBrains Mono or the system's monospace fonts), line height, cursor shape, what the bell does (flash, sound, or nothing), how many lines are kept above the screen, and copying on select.
- Folders inside folders (a slash in the group: Production/Web), shown nested and foldable, with settings taken from the folders above; and duplicating a host.
- Find anything with Ctrl+Shift+P: connect to a host, switch to an open tab, go to a section, or lock, by typing.
- Encrypted backup: save the vault to one file, opened only with the master password, and restore what it has into a vault, without a sync server.
- Snippet folders: a snippet can be put in a folder, and the snippets page lists them by folder.
- Biometric unlock: a fingerprint or face on Android, Windows Hello on Windows, turned on per device in Settings, Security with the master password, which always keeps working too.
- Identities: a username with a key or a password, saved once and chosen by any number of hosts or groups; changing it changes all of them.
- Import hosts from an SSH configuration (~/.ssh/config, or a chosen file): names, addresses, users, ports, key files, and jump hosts, with the hosts already saved left out.
- Settings in one place: general, terminal, security, master password, account and sync, and keyboard shortcuts, saved together with one bar. The language and theme are now remembered, the lock time can be chosen, and on Android the vault can lock when the app goes to the background and the app can be kept out of screenshots.
- Two-factor sign-in for sync accounts: turned on in Settings, Security with an authenticator app, then signing in, changing the master password, and recovery also ask for its code. An administrator can turn it off for a user who lost the app.
- On the desktop, files show this computer beside the server; drag between them to upload or download.
- On the desktop, files open as a tab with a file manager's table: sortable columns, Ctrl and Shift selection, double-click, right-click, and keys.
- Keyboard shortcuts for connections and tabs, with a list of them; tabs close on a middle click and have a right-click menu.
- On the desktop, hosts as a grid of cards with a right-click menu, edited in a side panel beside them.
- A desktop layout for wide windows: a sidebar with every section, each opening in place, and the session tabs above.
- Known hosts: see the trusted server keys with their fingerprints, and stop trusting one.
- Files: cancel a transfer, download and upload whole folders on the desktop, and select several entries to download or delete together.
- Edit text files on the server, with a warning when the file changed there since it was opened.
- Files: rename, permissions, copy the path, and delete (folders with their contents, after asking); hidden files and sorting; go to a path; and a host's files opened directly from its menu, without a terminal.
- SSH certificates: a key can carry an OpenSSH user certificate, offered first when it signs in, with who it is for and until when shown on the Keys page.
- Keys: generate Ed25519 or RSA 4096 keys, import from a file, see fingerprints, copy the public key, install it on a server, and export the private key protected by a passphrase.
- A local terminal on the desktop: PowerShell, Command Prompt, or WSL on Windows, in a tab like a session.
- Telnet hosts, for devices that have nothing else, through jump hosts and proxies like SSH, with a warning that Telnet is not encrypted.
- Proxies: reach hosts through a SOCKS5 or HTTP proxy, with a password if it asks for one, chosen per host or per group.
- Agent forwarding per host: the server can sign in onward with the vault's keys during the session, without the keys leaving the device.
- Jump hosts: connect to a host through another saved host, or a chain of them, set per host or per group.
- Port forwarding: local, remote, and dynamic (SOCKS5) rules through saved hosts, synced across devices, turned on and off from their own page.
- Split view on wide screens: two sessions side by side.
- Autocomplete from the server's own history and from snippets, and the saved password offered at a password prompt; nothing typed is stored.
- Connection history across devices, with recent hosts for one-tap reconnecting.
- Terminal color schemes and font size, kept in step across devices; search in the terminal; renaming a tab.
- Host tags and search, group settings that hosts inherit (username, key, startup snippet, environment variables), and environment variables per host.
- Snippets: saved commands to run in a session, on several hosts at once, or when a host's session starts.
- Files over SFTP in an open session: browse folders, download, upload, and create a folder.
- Change the master password in the client, and recover a forgotten one with the recovery key.
- Invitations: an administrator invites an email address from the admin panel, and registering with the code confirms the address, with or without email configured.
- The admin panel: first-run setup with a one-time token, administrator sign-in with a password and an authenticator code, users and their devices, settings with values locked by the environment, and the activity log, in English and Hebrew.
- End-to-end encrypted sync: create a sync account from the client with a one-time recovery key, sign in on another device and approve it from a signed-in one or by email, and keep hosts, keys, and trusted host keys in step, with conflicts going to the newer edit.
- Accounts on the sync server: registration with email verification, sign-in per device, approval of new devices, device revocation, master password change, recovery with the recovery key, and security emails in English and Hebrew.
- A local encrypted vault in the client: a master password, saved hosts in groups, private keys, and trusted host keys, all encrypted on the device; automatic lock after 15 minutes.
- SSH sessions in the client: connect with a password or a private key, sessions in tabs, host key verification with a warning when a server's key changes, and an on-screen key bar on Android.
- Project foundation: repository baseline, sync server shell with health checks and a settings registry, admin panel shell, client app shell for Windows and Android, Docker definitions, workflow scripts, and CI.
- The sync server supports PostgreSQL 16 and newer, so it can use a database server you already run instead of the one in `docker-compose.yml`.

### Changed

- A dropped connection comes back in the same terminal, with everything that was on the screen and a line that marks when it dropped and when it returned. Reconnect is also in the tab's menu, and stays possible after the automatic attempts end.
- Reconnecting uses the host's credentials as they are saved now, and asks again for a password that is not saved.
- Running a snippet on several hosts offers SSH hosts only.
- Sync feels immediate: a change is sent within about a second, and changes from other devices arrive when the app comes to the front and every 15 seconds while it is in use. The sync card shows the last sync, what went wrong, and how many changes wait.
- The recovery key is shown and confirmed before the account is created, so leaving that page, or a lock, never loses it.
- An import ends by naming what it added, what was already saved, and what could not be used and why; jump hosts that were not saved are created, with every hop of ProxyJump.
- The host editor starts with the address and needs only that; the password is always there, and the rest is in folded parts. On the desktop edits are saved as you type, with an undo; on the phone, leaving with changes asks first; and locking the vault saves a valid draft.
- The PostgreSQL 18 image digest in `docker-compose.yml` is refreshed; it still runs PostgreSQL 18.6.
- Development and test secrets are generated, never fixed: `scripts/local.sh up` creates the development `.env` with random secrets the first time (readable only by you), and refuses to start with placeholder values; each verification run generates its own test database password and key. An existing development `.env` that still holds `change-me` must be replaced: `scripts/local.sh up` then prints one command that deletes the development data (`nuke` asks first), keeps the old `.env` as `.env.old` only after the delete succeeded, and starts again with new secrets. `scripts/local.sh nuke` now exits with an error when it is cancelled.
- The client's tests keep no fixed keys or passwords: each verification run makes its own PuTTY and OpenSSH test keys (with puttygen) and its own passwords, passphrases, tokens, and codes, and the test SSH server's secrets reach its container through the environment, not on the docker command line. A guard fails when a private key file is tracked.

### Fixed

- Disconnecting or closing a tab, or stopping a forward, while it is still connecting or waiting to reconnect now really ends it, and a startup command does not run any more.
- A session that drops while the vault is locked reconnects to a server whose key is already trusted; an unknown server waits for the unlock, and a changed key is still refused. The history gets its end times after the unlock.
- A command sent to several hosts no longer runs again when its session reconnects; the host's own startup snippet still does.
- Back on Android goes to the previous place and never ends a session; from the first screen it leaves the app with the connections open, also on Android 11 and older.
- Changing the window's size, the tab, or the split view no longer closes a files tab or starts a terminal over.
- Typing goes to the terminal in view at once after changing tabs, closing a dialog, or unlocking.
- Files opened without a terminal also keep the connection open on Android while another app is in front.
- The size shown under a terminal follows the window and the split view at once.
- An entry or setting saved by a newer version no longer stops sync or unlocking: it is kept and synced as it is, and not shown.
- A vault file that is damaged, from a newer version, or open in another copy of Tildeck shows a clear screen with what to do instead of loading forever, and the unlock button never stays busy after an error.
- Two running copies of Tildeck can no longer write over each other's vault.
- Connecting the same vault to a new server or a new account sends every entry, without a warning that the server was restored from a backup.
- After recovery from the sign-in page the open vault is shown, not the empty form.
- A setting changed on another device no longer shows as an unsaved change on an open settings page.
- PuTTY sessions with names in an older code page no longer stop the import.
- A server whose RSA or ECDSA key is trusted is asked for that key first, instead of warning that its key changed.
- A host's own username, password, or key wins over its group's identity.
- A connection stops with a message when its jump host, proxy, or key was deleted, instead of connecting without it, and deleting one names what uses it first.
- A server that hangs up before sign-in is reported as a dropped connection, not as a wrong password.
- Checking a new server's key, or typing a one-time code, for more than 15 seconds no longer ends the connection.
- Biometric unlock on Android asked for the fingerprint before the app was back in front, so the system closed the prompt unseen and only the master password was left; it now asks when the app is in front, and again after the system closes it.
- A transfer cancelled just as it started, while its file was opening, kept going; it now stops.
- Email addresses are checked without a pattern that crafted input could make slow.
- The terminal tells programs where its cursor is counting from 1, as other terminals do; it was one row and one column short.
- A sync server that goes back to older data is reported instead of being followed quietly; this device's changes wait until you confirm the server was restored from a backup.
- A deletion now proves it came from one of your devices: the sync server can no longer delete entries on your devices by itself.
- Servers that ask for more than a password at sign-in (a one-time code from an authenticator, Duo) now show their questions instead of getting the password for each one; this also works with a key, and a refused password is asked for instead of sent again.
- A device's id and the master password are no longer enough to get a token for a device that is still signed in: it needs approval again.
- Server hardening from the security review: an email confirmation link needs a button press (mail scanners open links); link tokens stay out of the access log; a TOTP code sent twice at once signs in once; a disabled account cannot collect an approved device; request bodies are capped before they are read; the device idle limit is at most ten years.
- The client refuses weak key derivation settings from a server, and plain http to any sync server but one on this computer.
- Sign-in limits hold: a client can no longer pick the address it is counted under, attempts sent at once no longer get past the limit together, and an unknown email or administrator takes as long to refuse as a wrong password.
- A hostile server could make a download write outside its folder on Windows through a file name; every server name now becomes one safe local name, checked to stay inside the folder.
- A device that had its own vault and locked while waiting for approval could have that vault replaced by the account's when the approval arrived. It now waits until the vault is open, and a different vault is refused as at sign-in.
- A host's environment variable that the server does not accept no longer fails the session; it is skipped, as ssh does.
- Two-factor codes typed with non-ASCII digits are refused like any wrong code instead of failing with a server error.
- Account changes sent at the same time on the sync server are handled one after the other: an approved device's claim token works once, two-factor sign-in is turned on, off, or reset once and always asked for once it is on, a sign-in or password change sees a change that finished first (a new password, a disabled, deleted, or recovered account, a revoked device), and a revoke waits for a change from that device that has started. A sign-in or administrator change that overlapped turning two-factor sign-in off or deleting the account gets its usual answer instead of a server error.
- A new device that was approved but has not finished connecting no longer gets access through another sign-in with its id: it waits for approval again, as the security model says.

### Security

- When a database statement fails, the sync server's log shows the statement without its parameters.
- The admin panel's dependencies are updated with upstream security fixes.
