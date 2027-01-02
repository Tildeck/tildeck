# Changelog

All notable changes to Tildeck are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

### Added

- Automatic backups: the server copies your vault to storage you choose, S3, SFTP, FTP, or WebDAV, once a day when something changed, also while your devices are off. Add a destination under Settings, Backup. To restore, choose a backup, see what was deleted or changed since, and mark what comes back. The backups are encrypted with your vault's key. The server keeps the access details of the destination and can use them, so give it an account that reaches only that folder. An administrator can turn automatic backups off. Shared vaults are not included yet.
- Move hosts or a whole group to another vault, from the menu of a host, a selection, or a group. Passwords, keys, and everything else they use go along, and what nothing else uses leaves the old vault. Before the move, Tildeck shows what goes, what stays behind, and who else uses the same key. Nothing is deleted until the server has the copies.
- A cloud account can be linked in a shared vault, and its machines appear as hosts for the whole team. Choose the vault when you link the account. Editors and managers can refresh it, and everyone with access to the vault gets its key, so use a separate key that can only read. When you remove a person, Tildeck names the accounts whose key to replace. Version 0.3.0 shows the hosts, but not the account.
- Copying a host to another vault copies its saved databases and port forwarding rules too. The passwords of the databases are copied only if you tick them.
- When you copy or move a host of a shared vault, your own sign-in details for it go along. Nobody else in the other vault gets them. In your personal vault, they become the sign-in of the host.
- The sign-in of a database on a shared host can be saved in the shared vault, for the whole team. Everyone in the team needs this version to see it.
- A host or a group in a shared vault can be set so that every user signs in with their own details. Each user chooses an identity from their personal vault, or a username with a key or a password, and the choice syncs to their own devices only. A saved password is sent only to the server it was first used with: if the server's key changes, the app asks first. "My sign-in details" in the host's menu changes the choice. Version 0.3.0 and earlier ignore the setting, and they put the details that a user saved this way into the encrypted backups they make, so update the app on every device that uses the vault.
- A group that is linked to a cloud account can be moved to another vault, and the account moves with it. Hosts that you deleted do not come back when the provider shows their machines during the move. The app reads the account before the move, so the move needs a key that works.

### Fixed

- The terminal stays still while you type with suggestions on. On a phone, the suggestions appear over the output, beside the command, and no longer change the size of the terminal. On Windows, the list stays where it opened instead of following every letter. Files, branches, services, and containers of the server no longer disappear and come back with each letter.
- Suggestions no longer show at a password prompt that shows a star for each letter.
- Linking a cloud account to a group, or changing the settings of a link, keeps the username of the group unless you type another one.

## 0.3.0 (2027-01-01)

### Added

- Versions to try before a release appear on the releases page of GitHub, marked as Pre-release, for Android and Windows. They install over the regular app, and nobody is offered one as an update.

### Changed

- On a phone, Tildeck has a new look: large titles, lists in rounded groups, menus that open from the bottom of the screen, a flat tab bar, and coloured icons in the settings. The menu button is at the top of the hosts, and every action is still there. Windows and tablets keep their look.
- In Hebrew, a saved host is called a connection, and an open one a session, because a host is not always a server.

### Fixed

- On a phone, the list of hosts keeps its room above the open keyboard, so the hosts that a search finds stay in view.

## 0.2.1 (2026-12-31)

### Added

- What fills a disk. Click a disk in the server usage panel, and the folders and files on it are listed from the largest, each folder opens to what is inside it, and any of them opens in the files. The scan runs only when you ask for it, at the lowest priority, and can be stopped. Nothing is installed on the server. When the user of the connection may not read everything, `sudo` is used only if it needs no password.
- A small client for the PostgreSQL, MySQL, MariaDB, and Microsoft SQL Server databases of a server. It opens from the menu of the terminal, or from a button beside a database container, over the same SSH connection. Nothing is installed, and no port is opened on the server or on your device. Choose a container and its user, password, and database are filled in from its settings, or connect to a database that is installed on the server itself. Browse the tables with sorting and filters, or run any SQL, stop it, and copy the results. The sign-in is saved encrypted and syncs to your devices. A database on a host of a team's shared vault is not saved.

### Changed

- A press anywhere on the row of a group opens or folds it, and the number of its hosts is a tag with a server icon.
- On a phone, keys, identities, known hosts, port forwarding, snippets, and history are in a menu that opens from the side, from a button beside the logo.
- The terminal settings are four pages: Terminal look, Typing and copying, Connections, and Logs and history. What you already chose is kept.
- On a phone, the bar above a connection has a button that closes it, and a connection that ended can be closed from its message.

### Security

- A new device shows a 6-digit code, and approving it, in the app or from the email, needs that code typed. An app from before this version cannot approve a device or be approved on a server with this version: update the server and the apps together.
- The server refuses requests that take far more memory to read than their size. Requests outside sync may have up to 128 KiB, before 1 MiB, and a device sends its changes only after the address of its account is confirmed.
- The address of an account is a plain email address. A name beside it, or several addresses, is refused.
- After a restore of the database, the server reads the history of a team again when what it remembers no longer matches.
- Failed sign-ins of somebody else no longer keep you out of your account. Wrong passwords and recovery keys are counted for the address they come from, and wrong two-factor codes are counted apart from them. Administrators sign in under the same rule.
- An email tells you about repeated failed sign-ins to your account, and another one about wrong two-factor codes that came with your right master password. Each is sent at most once a day. Operators set the two numbers in the settings, or with `SIGNIN_ALERT_FAILURES` and `SIGNIN_ALERT_CODES`.
- When the mail server, its port, or its connection security changes in the panel, the SMTP password has to be typed again. **For operators:** an SMTP password from the environment is used only when the panel sets none of the three. A server that has only `SMTP_PASSWORD` in the environment has to set `SMTP_HOST`, `SMTP_PORT`, and `SMTP_SECURITY` there too, or it sends no email after the update. The checks on the overview say so.
- The email that confirms an address can be sent again 5 times in 15 minutes. The app shows when a request was refused, and no longer says that the email was sent.
- Saving or replacing a file on a server, and deleting a folder there, stay with the file and the folder you chose when another user of the server changes them meanwhile. Tildeck stops with an error instead.
- A deletion that did not come from one of your devices is never passed on to your other devices.
- Text that a server sends can no longer make the app stop answering or fill its memory: very long prompts, a character repeated without end, and commands that never stop writing.
- Control keys hidden in a snippet or in a command from the history are left out when it is put on the line.
- A file on a server that is named only `.bat`, `.exe`, or another ending of a program is no longer opened in a program of this computer.
- **Copy as an ssh command** works only for hosts whose user names and addresses every shell reads the same way. For other hosts Tildeck says so and copies nothing.
- An imported host never has agent forwarding turned on, whatever its file or its group says. The report of the import says for how many hosts it was left off, and you can turn it on in the host.
- A sync server that shows another email address for your account no longer makes a device forget what it knows about that server. Deleted entries stay deleted, and Tildeck still tells you when the server went back to an older state.
- **Run** in the list of commands starts a command at once only when its row shows all of it. Otherwise the whole command is shown first, with **Run** and **Cancel**. Characters that cannot be seen are removed from commands in the list.
- Pictures on a server open at no more than 2048 pixels on their longer side, and take much less memory. Too large to open, and offered as a download instead: a PNG, a GIF, a lossless or transparent WebP, or a JPEG saved in several passes of more than 16 megapixels, an animation of more than 4, and any other picture of more than 1000.

## 0.2.0 (2026-12-29)

### Added

- Import from Termius on Windows: hosts with their groups, tags, ports, jump hosts, and port forwarding rules, and the keys, identities, snippets, and known servers. It reads the data Termius keeps on this computer. Passwords and passphrases come only when you ask for them, and what cannot be brought is listed.
- The line under the terminal shows the server's operating system and how long an answer from it takes.
- Language, theme, look, keyboard shortcuts, the question before closing a connection, the terminal editor, and how files are shown are the same on all your devices. What was already chosen on one device reaches the others.
- A time zone setting for the server. Every date and time in the admin panel and in emails is shown in it.
- Files has a button that opens another server beside the first, to copy between the two.
- The CPU, memory, and disk use of a Linux server is shown under the terminal. Clicking it opens a panel with live graphs, every disk, the processes and a way to end one, and the open ports, each of which opens on your device with one click. On a phone the panel opens from the menu of the terminal. Nothing is installed on the server, and a switch in Settings turns it off.
- On a server with Docker, the same panel lists the containers by Compose project, with their state, CPU, and memory. Each can be started, stopped, and restarted, and its live log or a terminal inside it opens in a new tab. When the user of the connection may not run Docker, `sudo` is used only if it needs no password.

### Changed

- Connecting to a server is one clear path, the same on a new device and in the settings: the server's address, then a new account or an existing one. A new device can create the account and its vault together, and the app says at once when a server is closed or needs an invitation code. The device's name is taken from the system.
- A server's address always starts with `https://`. A pasted `http://` address is changed to `https://`.
- The cloud button shows the state of the sync: up to date, working, changes waiting, a problem, or not connected. The sidebar on the desktop has it too.
- New connection opens your recent hosts, with a form for another address under them, instead of the list of hosts.
- Emails from the server have a design of their own, in light and dark, in English and Hebrew. An invitation shows the server's address, the code, and until when it is valid, with a button to download Tildeck.
- The guide for moving from Termius is now a guide for importing hosts from any spreadsheet.
- The name of a host is shown in full on its card, however long.

## 0.1.0 (2026-12-28)

The first release of Tildeck: an SSH client for Windows and Android with end-to-end encrypted sync through a server you run yourself.

### Added

#### Hosts

- Hosts with tags, notes, and environment variables, in groups that can hold other groups. A host takes from its group what it does not set itself: sign-in, port, jump hosts, proxy, startup snippet, color scheme, font, and terminal settings.
- A mark for every host: the logo or an icon of its system, found on the first SSH connection or chosen, on a colour of your choice.
- Search by name, address, tag, or note, sort by name, last use, or date added, and show the hosts as a grid or a list on the desktop.
- Type an address, such as `ssh user@host -p 2222` or `telnet host`, in the search to connect at once. Quick connect takes a saved key, an identity, a jump host, or a proxy, and offers to save the host.
- Select several hosts to connect or duplicate them together, or to move, tag, delete, or set a key or an identity for them, with an undo.
- Import from an SSH configuration and `~/.ssh`, PuTTY, KiTTY, SuperPuTTY, MTPuTTY, WinSCP, SecureCRT, MobaXterm, Ansible inventories, and CSV. The import ends by naming what it added, what was already saved, and what it could not use. A short guide helps you move from Termius.
- Export the hosts as CSV, or the SSH hosts as an Ansible inventory, without passwords or keys, and copy a host as an `ssh` command or an `ssh://` link.
- Linked cloud groups: the machines of an AWS (EC2 and Lightsail), DigitalOcean, Azure, or Hetzner Cloud account appear as hosts. A refresh keeps your own edits, and machines that are gone are removed only when you say so.
- Find SSH servers on the local network and add them as hosts.
- `ssh://` and `telnet://` links open the quick connect form with the address filled in, and never connect by themselves. On Windows, this needs the installed app, chosen for these links in the default apps of the system.
- On Android, a host can have a shortcut on the home screen.

#### Connections

- SSH with a password, a key, or a server's own questions, such as a one-time code. When a sign-in is refused, you can try another password, key, or identity in the same tab.
- The key of a new server is shown for you to check. When the key of a server you trust changes, the connection stops with a warning and goes on only if you accept the new key. Known hosts lists the servers you trust.
- Jump hosts, several in order, and SOCKS5 and HTTP proxies, for a host or a whole group.
- Relay agents: reach the SSH hosts of another network without a VPN, through a small container that runs there and your sync server. See the guide for [the person who runs an agent](https://github.com/Tildeck/tildeck/blob/main/docs/relay-agent.md) and [the protocol](https://github.com/Tildeck/tildeck/blob/main/docs/relay-protocol.md).
- Port forwarding: local, remote, and dynamic (SOCKS5) rules, which connect again after a drop. The rules of your own vault can start with the app, on the devices you choose.
- Mosh for a host's terminal, which goes on when the network changes or the device sleeps.
- Telnet, serial ports on Windows, and local terminals on Windows with PowerShell, Command Prompt, Git Bash, or WSL.
- Agent forwarding for a host: the server can sign in onward with your vault's keys while you are connected, and the keys stay on the device.
- A dropped connection comes back by itself in the same terminal, in a new shell below the earlier output. After a sign-in with a security key or a key that never leaves the device, you reconnect yourself.
- A connection log with every step, to read or copy when something fails.
- A post-quantum key exchange (ML-KEM with X25519) with servers that support it, and a switch that allows old algorithms for a host that supports nothing newer.
- On Android, connections stay open while another app is in front, with a notification that names them and can disconnect them all.

#### Terminal

- Tabs that can be moved, renamed, duplicated, and reconnected, and that show the running command, new output, and a session that waits for your answer.
- Workspaces on the desktop: up to 16 terminals side by side in one tab, with sizes you choose, or one large with the others beside it. A workspace can be saved and opened again.
- Type in several terminals at once.
- Suggestions while typing, from the session's commands, the server's history and files, your snippets, the options of about 70 common commands, and values such as git branches and containers. A list of the commands you ran can be searched and run again on any host.
- At a password prompt, the saved password of the host is offered, and those of the identities in the same vault.
- Color schemes, fonts included in the app, and font size, for all terminals, a group, or one host. Nerd Font icons show with every font.
- Search, highlighted words such as errors and warnings, links that open in the browser, and a question before pasting several lines that would run as they arrive.
- Character sets and terminal types for older servers and devices.
- On a phone, a key bar with groups you can arrange, a keypad, gestures, and keys for the volume buttons.
- Session logs, off until you turn them on: encrypted with the vault, searchable, and with bookmarks and comments. Logs on the device are deleted after 30 days unless you choose another time, and bookmarked ones are kept. With an account, the last 256 KB of each saved host's last log also sync, encrypted, until a newer log replaces them or you delete the log. A bookmarked log stays synced.
- History of connections across your devices, to connect again or save an address as a host.
- Snippets in folders, with variables that are asked for when they run, on one host, on several SSH hosts at once, or when a host's session starts.

#### Files

- Files over SFTP, in a tab of their own or from a host's menu. On the desktop, two sides each show this computer or a server, with copying between any two.
- Upload, download, and copy files and whole folders, also from one server to another. Transfers show speed and time left, can be paused, and go on where they stopped after a dropped connection.
- Rename, change permissions, create folders, and delete, with a question before a file is replaced.
- Pictures and text open without saving them. The text editor has line numbers, syntax colours, and search, and warns when the file changed on the server. On the desktop, a file also opens in a program of your choice, and each save goes back to the server.
- Give files or pictures to an open SSH terminal by dropping, pasting, or sharing them from another Android app.

#### Keys and identities

- Generate Ed25519, RSA, and ECDSA keys, or import OpenSSH, PuTTY, and OpenSSL ones, also with a passphrase. A key can carry an OpenSSH user certificate.
- Install a public key on a server, with a check that it signs in before the host uses it.
- Keys that never leave the device, in the phone's secure hardware or the computer's security chip, and keys on a FIDO2 security key such as a YubiKey.
- Identities: a username with a key, a password, or both, saved once and used by any number of hosts and groups.

#### Vault, sync, and teams

- Hosts, passwords, keys, identities, and snippets are kept in a vault encrypted on the device with a master password. Tildeck works without an account or a server.
- The vault locks after 15 minutes without activity, or another time you choose. You can also let a fingerprint, a face, or Windows Hello open it, and from Android 11 the phone's screen lock.
- End-to-end encrypted sync between your devices through a server you run. The server cannot read what the vault holds. The one exception is a host you reach through a relay agent: the server sees its address and port. A new device is approved from one that is signed in, or by email when the server can send it.
- A recovery key, shown once, is the only way back into an account after a forgotten master password. While you still know the password, you can replace a lost key with a new one.
- Two-factor sign-in with an authenticator app, signing out all other devices, changing the email address when the server can send email, and deleting the account.
- Encrypted backup of your own vault to one file, and restoring it, without a sync server. Shared vaults and keys that never leave the device are not in it.
- Teams with shared vaults: share hosts, groups, keys, identities, snippets, proxies, and port forwarding rules, with a role for each person in each vault. When you take away someone's access, the vault gets a new key and the app lists the hosts whose passwords and keys should be changed. When someone leaves the team or the server's administrator cuts them off, the server stops serving them at once, but the vault gets a new key only when an owner removes them from the team.

#### App

- English and Hebrew, right to left included, with three looks, each light and dark.
- Layouts for phones, tablets, and the desktop. On Windows, the tabs are part of the title bar.
- A command palette that finds hosts, tabs, snippets, settings, and actions.
- Keyboard shortcuts for the app's commands, which you can change or remove, with a ready set of the keys of Termius.
- A Windows installer for the current user, without administrator rights, a zip that runs without installing, and an Android APK. The installed Windows app can update itself, after it checks the file against the checksum GitHub publishes.

#### Server and admin panel

- A sync server in one container, with PostgreSQL 16 or newer: the one in `docker-compose.yml` or one you already run. The [deployment guide](https://github.com/Tildeck/tildeck/blob/main/docs/deployment.md) covers the first start, the HTTPS proxy, backups, [restore](https://github.com/Tildeck/tildeck/blob/main/docs/deployment.md#restore), and upgrades.
- An admin panel in English and Hebrew: users and their devices, invitations, teams, relay agents, settings, and an activity log. It cannot open a vault. For connections through a relay agent, the activity log shows the user, the device, and the address and port.
- Settings that can be changed in the panel or set in the environment, which then locks them in the panel.
- An administrator can require two-factor sign-in, change a user's email address, and turn off teams or relay agents. An account that its owner deleted can be restored for 7 days, or another time you set. An account that an administrator deletes is erased at once.
- `python -m app.reset_administrators` on the server lets an operator who lost the administrator's sign-in set up again. It deletes every administrator account, and needs a restart of the server.
