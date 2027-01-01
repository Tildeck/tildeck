# Teams: shared vaults (design)

Status: Approved by Shlomi on 2026-12-17 (proposed on 2026-10-02). On 2026-12-26 he decided to build it before the first release. Built: phases 1 to 3, on the server and in the app, with the app's Team section in Settings, the server setting that turns teams off, and the team pages of the admin panel with the cut-off. How teams are protected is defined in [Teams and shared vaults](security-model.md#teams-and-shared-vaults) of the security model, which he approved on 2026-12-27 and which decides where the two documents differ.

Termius Team shares hosts, keys, identities, snippets, and port forwards among the members of a team, with roles, and lets each member keep a personal vault beside it. This document designs the same for Tildeck while keeping what docs/security-model.md promises: the server and its operator never see plaintext, and cannot change a vault without detection. The security model defines what a member who leaves can still read.

## What users get

- A **team** is a group of accounts on one server, created by any account and administered by its owners. An account belongs to any number of teams.
- A team has one or more **shared vaults** ("Production", "Customers"). Each holds hosts, groups, identities, SSH keys, snippets and their folders, proxies, port forwarding rules, saved databases (added on 2027-01-01), and trusted host keys. A member sees their personal vault and every shared vault they are given, side by side: the hosts list shows a vault switcher and, in "All vaults", a badge on each host for its vault.
- **Roles per shared vault:** *reader* (uses entries: connects, runs snippets; cannot see saved passwords or private keys in the editor, though the app uses them to connect, see "What readers can and cannot do"), *editor* (adds and changes entries), *manager* (also adds and removes members of that vault). Team **owners** create shared vaults and manage team membership.
- **Moving and copying:** an entry can be copied from the personal vault into a shared one (and back, by editors). Hosts and groups can also be moved between vaults (added on 2027-01-01). A host in a shared vault can use an identity from the same vault only, so a shared host never points at someone's personal key, and a personal host cannot use an entry of a shared vault.
- **Invitations:** an owner or manager invites an email address, whose owner needs an account on the server to accept; the invited member accepts in the app, and the person who invited them then chooses their vaults and roles and adds them. Admins of the server keep doing what they do today; they cannot read team vaults any more than personal ones.

## Different from the design approved on 2026-12-17

The security model was written after this design, and changes it in these points. Shlomi approved them on 2026-12-27.

**Members**

- The fingerprint is a number of 40 digits instead of words, so it is the same in every language. Both sides compare it, before accepting and before adding.
- The person who invited is the one who adds, and then chooses the vaults and roles. If they are away, someone else sends a new invitation. An invitation is valid for 7 days, and the app does not say when the address has no account.
- Every owner is a manager of every shared vault. Owners can rename and delete a team, and delete a shared vault.
- An account stops working with a team at once when it leaves or an administrator cuts it off. The vaults get a new key when a manager confirms.
- An administrator can cut an account off from a team and take that back, but not remove a member, name an owner, or delete a team, not even one with nobody left to manage it.
- The operator can turn teams off for the whole server in the admin panel. They are on by default. Turning them off stops the sync of teams and deletes nothing.
- An account's keys for teams can never be replaced. Someone whose keys were taken is removed and joins again with a new account and a new vault.
- An account that is invited, added, or removed gets an email, when the server can send email. An invited address without an account gets none.
- When the server shows other keys for a known account, the app stops the team that names them instead of only warning.

**Shared vaults**

- Losing access gives the whole vault a new key in one step, instead of encrypting old entries again one by one. A shared vault is limited to 8 MiB for this.
- The app of someone who leaves or is removed deletes its copy of the shared vault. What a deleted account wrote in one stays there.
- Shared vaults are not part of a backup file.
- After a new key, an entry that is missing or older than what a device had stays on that device, and the user sends it again or drops it. Waiting changes of someone who may no longer edit are dropped, and the app says so.
- After the server is restored from a backup, every team stops on each device until its user confirms the restore. The app then goes on from the older state, and shows who has access again. Changes to a team since the backup, also removals, people who left, and cut-offs, have to be made again, and entries deleted since are back. The newer entries that a device still has stay there until an editor sends or drops them. While a person who was removed has the key of a vault, the device sends nothing to it, unless its user lets them stay. Both ways to restore in deployment.md get one more line for this.
- A team or a shared vault that the server no longer has can still be read on the device, and copied to a new one.

**What a shared host can use**

- A cloud account can be linked in a shared vault. Editors and managers link, change, refresh, and unlink it. A reader sees when it was last refreshed, and its problems.
- Not shared: relay agents, device keys, security keys, workspaces, history, terminal logs, and settings. A shared host cannot be reached through a relay agent.
- A personal host cannot use an entry of a shared vault, for example a shared jump host.
- For a shared host without a password or key, each user types a password at every connection, or chooses a key of their own. The app remembers the chosen key for that host, and never the password.
- An editor can set a shared host or a group so that every user signs in with their own details: an identity of their personal vault, or a username with a key or a password. The choice is kept in the user's personal vault, and "My sign-in details" in the host's menu changes it, also for readers. A remembered password goes only to the server with the host key that the user accepted for it (see [security-model.md](security-model.md)).
- A port forwarding rule of a shared vault runs only when a user starts it.
- Copying an entry into a shared vault leaves out its passwords and private keys unless the user chooses each one. A host copied out of one comes without its group. A copied host brings its saved databases (2027-01-01). Moving takes the passwords and keys along unless the user clears them, and a group moves with its settings (2027-01-01).
- When a server's host key changes, a reader cannot accept the new one; an editor replaces it in the shared vault.
- Agent forwarding on a shared host offers only keys of its vault.
- The synced log of a shared host stays until the user deletes it, also when the host is deleted.

**Limits:** 100 members and 50 shared vaults in a team, at most 10 existing teams created by one account, 50 invitations a day for an account, and 200 bytes for a team's name.

## What readers can and cannot do

Readers receive the vault's key, because their app needs it to connect. The app hides saved passwords and private keys from readers in the editor and in exports, as Termius does, but a determined reader could extract them from a device they control. This is stated plainly in the app and in this document: read access to a shared host means access to its credentials. Teams that need to hide credentials from people should give those people their own credentials on the servers instead.

## The server

- New tables: teams, team members, shared vaults, shared vault access (account, role, the sealed `SVK`), the team log, invitations, and the member keys. The records of shared vaults have a table of their own that belongs to the shared vault, with a revision counter for each vault, so that deleting an account does not delete what it wrote for others. The personal records and their sync stay as they are.
- A shared vault syncs like the personal one, through its own routes and with its own cursor. A new key has a route of its own below `/api/sync/`, which takes the whole vault in one request and stores it in one transaction. The server checks the caller's role for pushes and returns only vaults the caller can read.
- The admin panel lists teams and their members (metadata only). It can cut an account off from a team, which stops the server from serving it, and take that back; the owners remove the member. It cannot add one: adding needs a key only a member's app has.
- Creating teams and sending invitations are limited, and the activity log also records invitations, role changes, and removals.

## The app

- The vault in memory becomes several vaults: the personal one, unlocked with the master password, and each shared vault, opened with its `SVK` once the personal vault is open. Locking locks all of them.
- The hosts list, keys, identities, snippets, and port forwards show a vault switcher, "All vaults" by default; editors are where they are today, with a vault field.
- A Team section in Settings (desktop sidebar) lists teams, members, roles, invitations, and each member's security number to compare.

## Recovery and leaving

- Recovery of a personal vault (with the recovery key) brings back the member keys, which are derived from its key, so team access survives a forgotten master password.
- An account that leaves a team, or is deleted, is no longer served by the server at once, and loses the key when a manager takes them off each vault; owners are warned that a team with a single owner cannot recover from that owner's loss, and asked to keep two.

## What it does not do

- No sharing with people who have no account on the same server.
- No per-entry permissions inside a shared vault: a vault is the unit of access, as in Termius.
- No hiding of credentials from readers (above).

## Phases

1. Member keys, their publication, the security number, and the team log, with tests against forged and withheld events.
2. Shared vaults with one generation: create, invite, accept, sync per vault, roles enforced by the server and checked by apps.
3. Removal with a new key for the whole vault; readers' restrictions in the UI.
4. Admin panel views, activity log entries, and the app's Team section.

Each phase is its own pull request with tests. The change to docs/security-model.md was approved on 2026-12-27.

## Decisions (Shlomi, 2026-12-17)

1. A reader can extract credentials from their own device. This is accepted, and the app says it openly.
2. An administrator of the server sees which teams exist and who is in them, and never what their vaults hold.
3. Two owners per team are recommended, not required.
