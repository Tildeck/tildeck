# Changelog

All notable changes to Tildeck are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

### Added

- The commands you run on saved hosts are kept, encrypted, in the vault, and can be searched and run again on any host. What the server does not show, such as a typed password, is never kept. Settings > Terminal turns this off or clears them.
- On the desktop, the snippets and the commands can stay open beside the terminal (Ctrl+Shift+S).
- Run a snippet on several hosts from the Snippets page: search, whole groups, or all hosts. The choice is remembered with the snippet, and on the desktop the hosts open side by side.
- Snippet folders can be created, renamed and deleted, and several snippets moved or deleted together; Undo brings deleted ones back.
- Snippets: search on the page and in the terminal's list, which now shows the folders and a preview, and can paste a command without running it, edit it, or add a new one.
- Port forwarding: a rule connects again on its own after a drop, with the terminals' waits and a countdown; can start with the app; is duplicated from its menu; starts and stops with a double click; and a local rule's page opens in the browser.
- Keys: open a key to rename it, see its details and where it is used, and change, remove or forget its passphrase; search; generate ECDSA and RSA keys of every common size, with a passphrase; import OpenSSL's formats (PKCS#8, SEC1, PKCS#1), also protected ones, from the clipboard, a file, or a file dropped on the page.
- Install a public key on a server with a check that the key really signs in before the host is switched to it; also on Windows servers, to another path, and never twice.
- Per host: allow old algorithms, off by default, for old network devices and servers that support nothing newer.
- A connection log in the tab, while connecting and after a failure: every step with its time, what was agreed with the server, its host key, and what it refused, to read or copy; and the host can be edited from there and connected to again.
- When a sign-in is refused, or a host has nothing saved to sign in with, type another password or choose a saved key or identity in the same tab, and save it for the host once the server accepts it.
- Web addresses in a server's sign-in question open in the browser, and its text can be selected and copied, for a device code sign-in.
- Keep-alive interval in Settings, Terminal: how often a quiet connection sends a small signal (10 seconds unless changed), or never.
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

- A startup snippet with variables asks for their values before the host connects, and the snippet editor explains variables.
- Editing a port forwarding rule that is running applies at once, only SSH hosts are offered for a rule, and deleting one can be undone.
- A key's passphrase that is not saved is asked for when connecting, once until the vault locks.
- Deleting a key or an identity names the hosts, groups and identities that use it first, and can be undone.
- The PostgreSQL 18 image digest in `docker-compose.yml` is refreshed; it still runs PostgreSQL 18.6.
- Development and test secrets are generated, never fixed: `scripts/local.sh up` creates the development `.env` with random secrets the first time (readable only by you), and refuses to start with placeholder values; each verification run generates its own test database password and key. An existing development `.env` that still holds `change-me` must be replaced: `scripts/local.sh up` then prints one command that deletes the development data (`nuke` asks first), keeps the old `.env` as `.env.old` only after the delete succeeded, and starts again with new secrets. `scripts/local.sh nuke` now exits with an error when it is cancelled.
- The client's tests keep no fixed keys or passwords: each verification run makes its own PuTTY and OpenSSH test keys (with puttygen) and its own passwords, passphrases, tokens, and codes, and the test SSH server's secrets reach its container through the environment, not on the docker command line. A guard fails when a private key file is tracked.

### Fixed

- A port forwarding rule that cannot start says why: a wrong password, a port in use, a port the device or the server does not allow, or an address that is not this device's.
- A key protected by a passphrase could not be exported again.
- A jump host's sign-in banner is shown too.
- Installing a public key no longer joins it to the last line of an authorized_keys file that does not end with a line break.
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
