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

## The client's parity wave (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| The commands run on saved hosts are kept in the encrypted vault, synced, and on by default. What the server does not show, such as a typed password, is never kept | Termius offers them on every device. One switch in Settings, Logs and history turns it off | Agent |
| Programs on a server may write to the clipboard, never read it; on by default, with a switch | tmux and vim users expect it. Reading would let a server take a copied password | Agent |
| A changed server key is refused also while the vault is locked. Only the public keys of open sessions' servers stay in memory then | Reconnecting must not weaken host key checking | Agent |
| Telnet does not reconnect by itself | A Telnet logout looks like a dropped connection | Agent |
| A host without its own password or key takes its group's | One rule for every inherited setting. An older host that asked for a password may now use its group's key | Agent |
| Files from a server that can run something never open by a click. Editing them in a chosen editor stays possible | A server must not be able to run a program on the user's computer | Agent |
| ChaCha20-Poly1305 and AES-CTR are offered before AES-GCM. The accepted set is unchanged | AES-GCM in the SSH library is about twenty times slower, which made transfers slow | Agent |
| Joining an account's vault keeps the account's entries when both sides have one, and adds a differing group under a numbered name | The account's data must never be overwritten by a device that joins | Agent |
| Password prompts are recognised in English and several other languages, not in Hebrew | Hebrew is allowed only in the locale files | Agent |
| An older app that edits a host, a group, or the settings drops fields it does not know. The changelog tells users to update every device first | Versions from now on keep unknown fields; nothing can change the versions before | Agent |
| `ssh://` links fill the quick connect form and never connect by themselves. On Android they reach the window that is already open | A web page must not start a connection, and a second copy of the app would open the same vault twice | Agent |
| `flutter_pty` is a patched copy in `app/third_party`, as `xterm` is | The published package ends PowerShell 7 and WSL at once on Windows and fails in home folders with Hebrew names | Agent |
| The volume keys type nothing until the user chooses a key for them | Taking them over by default would surprise | Agent |

## Mosh (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Mosh is a switch on an SSH host, off by default. The sign-in stays SSH | Older versions of the app connect to the same host with plain SSH | Agent |
| Mosh's packets use AES-128-OCB, written for Tildeck after RFC 7253 and tested with its published vectors and against `mosh-server` | The protocol fixes the cipher, and libsodium does not offer it. It protects only the terminal's traffic; the vault uses libsodium alone, as the security model says | Agent |
| When Mosh cannot connect, the reason is shown and plain SSH is offered, not used silently | The user chose Mosh for a reason and should know it is not active | Agent |
| Jump hosts, proxies, and agent forwarding do not work with Mosh | Mosh talks to the server directly over UDP. Termius has the same limit | Agent |

## Cloud accounts and network search (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Cloud keys are encrypted vault entries and sync to the user's other devices | A refresh then works on every device. The server sees only ciphertext | Agent |
| A refresh never replaces what the user edited, and never deletes a host by itself. Machines that are gone are offered for removal | A wrong filter or a provider error must not cost hosts | Agent |
| A refresh syncs first. Without a reachable sync server, the button still works | A host deleted on another device could otherwise return; that can still happen when the server cannot be reached, and preventing it needs a change of the security model | Agent |
| Azure machines inside scale sets are not listed | They come and go by themselves, and nothing here can test it without an account | Agent |

## Files, transfers, and joining after the reviews (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| A files tab and its transfers connect again and go on by themselves after a drop, with the terminals' waits and limit. A paused transfer stays paused | A phone changes networks all the time, and a cut download had to be resumed by hand | Agent |
| On Android 10 and later downloads go to the phone's Downloads without a question. Another folder is a choice in the settings or with Download to | It is what a phone user expects, and Android's folder picker refuses Downloads itself | Agent |
| A folder chosen with Download to is used for that download only | Choosing a place for one file should not move the next ones | Shlomi |
| Joining an account's vault is refused while this device holds entries it cannot read, and the message says how to bring the rest | They would be lost for good without a word | Agent |
| Joining, and deleting a group but keeping its hosts, add a numbered group rather than change what a host connects with | A host must not silently get another port, user, or key | Agent |
| The CSV export writes the port and username a host really uses | A host that takes them from its group was exported with port 22 and no username, and came back as a new host | Agent |
| An entry deleted on one device can return in two cases: another device moves to a new server first, or uploads again after a restored backup | A deletion carries no time in the approved security model. Closing this needs a change of the model. Open for Shlomi | Agent |
| A files tab and its transfers stay on the server they were opened on, also after the host was edited. Files opened anew use the new details | A transfer that goes on after a drop must not write its second half to another server | Agent |
| Reconnect in a files tab asks for a sign-in only after the server refused the last one, and then only for the same user | A sign-in as another user would move the tab and its transfers to other files | Agent |
| When the connection drops while the app asks about a taken name, the question closes and comes back when the transfer goes on. On Android it is also asked again if the file changed since the answer | The answer was given about one file on one connection, and only that file may be replaced | Agent |
| Undo takes back only values that nothing else changed since, and is hidden when there is nothing to take back | Undo must not delete what another device or another entry added | Agent |
| Up to eight files of a folder are copied at a time, and connections share the line about evenly. The amount on the way follows the measured speed | Folders of small files were slow, and a large file held up every other request on its connection | Agent |

## The account's pages in the client (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Deleting the account never touches the vault on a device. The page offers an encrypted backup first | The account and the entries are different things, and only the owner's devices can read the entries | Agent |
| Deleting needs the master password and a typed word, as erasing the vault does | It cannot be undone after the grace period | Agent |
| A device that takes a deletion back with its own valid sign-in keeps that sign-in. The server changed for this | The server replaced it before, so a lost answer signed the device out, and with one device nobody could approve it again | Agent |
| After the deletion date a refused device is told that it is signed out, not that the account is gone | A refusal cannot show which of the two happened | Agent |
| A new recovery key is shown before the server knows it, and a code is asked for only when the key is sent. The page says to keep the old key until the new one replaced it | A code expires while the key is written down, and a lost answer must not leave the user without a key that works | Agent |
| Deleting stays possible while the server requires two-factor sign-in that is not set up. A new email address and a new recovery key are not offered then | Leaving a server must not need setting up something new on it | Agent |
| A coming deletion or two-factor deadline shows in Settings and on the account page, not as a system notification | The app sends no notifications of this kind, and the pages are where it is handled | Agent |
| A server that requires two-factor sign-in keeps working with an older app until the grace ends, and the app shows the days left | Nobody should be cut off by an operator's change | Agent |
| A request to delete says how many days the user was shown, and the server refuses it when there are fewer now | An operator can change the days while the page is open, and an account erased at once cannot be brought back | Agent |
| Only the server's own answer counts as a deleted account. A refusal after a lost answer does not | A device that another device signed out gets the same refusal, and the account may still be there | Agent |

## Parity wave 2: workspaces and commands (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Terminals side by side are one tab, a workspace, that owns its layout. One terminal can fill it, and a workspace left with one terminal is a plain tab again | It is how Termius groups terminals, and a split survives switching tabs | Agent |
| A local shell that this computer lacks is not replaced by another, and saving the workspace keeps it for the computer that has it | Commands meant for one shell must not reach another | Agent |
| Saving a workspace is an explicit step. Connections that were never saved as hosts are left out, and the message says so | A layout that changes by itself would overwrite what the user saved | Agent |
| Typing in several terminals has one chosen set in the whole app, marked red, and it ends when the vault locks | Input must never reach a terminal the user did not choose | Agent |
| Default shortcuts are Ctrl+Shift letters, and every one can be changed on the device. A chord with the right Alt is never a shortcut | Shells, tmux, vim, and AltGr typing need the plain Ctrl and Ctrl+Alt letters | Agent |
| Reconnect, duplicate, and rename have no default keys | A slip on reconnect would drop a live session | Agent |

## Parity wave 2: terminal and suggestions (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Suggestions pop up at the cursor and also offer files, folders, and options of common commands. Enter inserts a chosen one and does not run it | Running a command is always the user's own Enter | Agent |
| On a phone the suggestions lie over the output beside the command, and on Windows the list keeps the column where it opened (2027-01-02) | A bar that takes room from the terminal resizes it, here and on the server, each time it comes and goes | Agent |
| Paths are looked up on the server only after the typed text is echoed on the screen | An unseen password must not reach a command on the server | Agent |
| Reading the server's history has its own switch, which follows the old suggestions switch until it is set | Who turned suggestions off still has no history read | Agent |
| A program cannot change the terminal's size; only the window does | The view never followed such a request, and a hostile size could use up the memory | Agent |
| A font and a text size can be set for a host or a group, in their editors | The session's own panel keeps its temporary text size, so it needs no question about whom a change is for | Agent |

## Parity wave 2: connections (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Reconnecting goes on until it succeeds or the user cancels, at most every 30 seconds, and at once when the network returns. An attempt is not repeated when a sign-in was cut off, when a server asked something on the way, or when the server refused the terminal. A target that is down behind a jump host that let us in silently is tried again | A sleeping laptop or a server that restarts needs longer than five tries, but repeated sign-ins could lock an account or send approval requests without end |
| A remote port that is refused after a reconnection is asked for again on the same connection | The dropped connection may still hold the port, and a new sign-in would not help | Agent | Agent |
| Port forwarding uses the SSH library's own forwarding. The number of connections is no longer shown on a rule | The library's documented feature replaced our own socket code, and it gives no count | Agent |
| An ssh or telnet link fills in the quick connect form and never connects by itself. The Windows installer registers Tildeck for these links without taking them from another program | A web page must not open a connection | Agent |
| Serial over USB on Android is not built | The maintained library for it is published only on JitPack, which builds packages on request. Open for Shlomi | Agent |

## Parity wave 2: files and pictures in a terminal (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Files dropped on, pasted into, or shared to an SSH terminal upload over its own connection, and their quoted paths are typed without Enter | The terminal stays in view, and nothing runs until the user says so | Agent |
| What another Android app shares waits for the unlock and for the choice of a terminal. Text loses its control characters and its last line break, and text of several lines always asks first | Another app must not type or run a command | Agent |
| The battery row opens the app's page in the system settings | The direct request needs a permission that Google Play restricts | Agent |

## Parity wave 2: forms and imports (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| An unfinished form is kept in memory, sealed with the vault key while the vault is locked, and is never synced. It does not survive closing the app | Nothing unfinished may reach another device or lie outside the vault's encryption | Agent |
| Passwords in WinSCP, KiTTY, and SuperPuTTY sessions are not imported | Those programs barely protect them. The user types them once instead | Agent |
| An import is written whole or not at all | Half an import cannot be repeated without duplicates | Agent |
| An imported gateway is taken as saved only when it has the key that the configuration names. Otherwise it is saved once more with that key | Connecting through the other key could sign in as someone else, or fail | Agent |
| Restoring a backup only adds entries that are missing, and an added one counts as older than any edit | A newer entry of another device must win, whether it arrives before, during, or after the restore | Agent |
| A click opens a host as before. Selecting with a click and connecting with a double click is a setting | Changing the click for everybody would surprise those who use it | Agent |

## Parity wave 2: session logs and updates (2026-12-24)

| Decision | Why | Who |
|---|---|---|
| Session logs are plain text on the device, off until turned on, and the app says that they are not encrypted | The approved security model has no format for them, and recording goes on while the vault is locked. Encrypting or syncing them needs a change of the model. Open for Shlomi | Agent |
| The passwords that the app can type on a connection (those of 8 characters or more of every saved host with the same address and of the identities, and any it did type) are blanked in the session log for as long as the log is open, also while the vault is locked. One typed by hand where the terminal shows it cannot be known | The app must not write a saved password outside the vault. An open session already holds its password in memory to connect again | Agent |
| A command line that holds a password typed by the app gets no suggestions and is not kept among the commands | Accepting a suggestion types the line again, also into the other terminals that receive the typing | Agent |
| On Android, erasing the device's vault deletes the logs too, and a new vault is not created before they are gone | They could otherwise be read in a new vault | Agent |
| A phone copies a log of up to 250,000 characters and offers to save a longer one | Android drops larger clipboard data without an error | Agent |
| A small file beside each log, in the folder `connections`, says which history entry it belongs to | Address and time can fit two sessions, or another device's | Agent |
| Logs stay until deleted, unless the user sets a limit of a week to a year | Nothing is deleted silently | Agent |
| The installed Windows app can update itself, by a click only, from the project's own GitHub release, after comparing the size and the SHA-256 that GitHub publishes | The checksum protects against a broken or replaced download, not against a stolen GitHub account; a signed installer would, and signing costs money | Agent |

## Parity wave 3: workspaces and logs (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| The tabs, splits, and side panel start at a window 600 wide and 480 high, on Windows, tablets, and open foldables. Below 1000 the sidebar is icons and opens over the page | Termius stays a tabbed app in half a screen. A phone on its side stays a phone | Agent |
| A saved workspace returns to its folders and types the command that was running, without Enter | Running a command is always the user's own Enter. It is saved only while the command history is on | Agent |
| A log beside a terminal opens in the side panel, and otherwise in a tab. It is not a pane of a workspace | It covers reading an old log while working, without a second kind of pane | Agent |
| A bookmark that cannot be read counts as a bookmark | The cleanup must not delete a log that someone chose to keep | Agent |
| Bookmarks and comments of session logs are files beside the logs, unencrypted like them, and are deleted with them | They say no more than the log itself | Agent |
| Text shared from another Android app is offered to saved SSH hosts, not to telnet hosts that are not connected | It could be typed into the telnet server's sign-in question | Agent |
| What is shared is given only to the server that was chosen. When its address is corrected after a failure, the text is dropped | It must not reach another server | Agent |
| A workspace's folder and command, and a snippet, that wait for a connection are dropped when the address, port, protocol, or route is corrected, and the values of a startup snippet are asked again. Another user name keeps them | They belong to the server they were meant for | Agent |
| The shortcut set of Termius is a choice, and Tildeck's own stays the default. Ctrl+V can be added as a second key for paste | Shells, vim, and tmux use the plain Ctrl letters | Agent |
| Ctrl+C copies while text is selected in the terminal, and otherwise goes to the program | Windows Terminal does the same, and people expect Ctrl+C to copy | Shlomi |
| No second window | Flutter 3.44 has it only behind an experimental flag that is not meant for production | Agent |

## Parity wave 3: terminal (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| The input line under the terminal is off by default and shows only at a prompt that is recognised. At any other question the typing goes straight to the server | It must never hold a password that a server asked for | Agent |
| Of the kitty keyboard protocol, the two parts that programs use most are supported. Images in the terminal are not | The parts are enough for Shift+Enter and similar keys. Images would let a server fill the memory | Agent |
| The texts that explain command options come from the Fig project (MIT, a fixed commit), corrected for Linux, and are part of the app | Nothing is asked from the network while typing | Agent |
| Git branches, services, and containers are read for suggestions with fixed commands on a channel of their own, without sudo, and only after the server showed the typed text | The terminal's own shell is never touched, and an unseen password must not reach a command | Agent |
| A startup snippet on a Telnet host is typed only at a shell prompt that is recognised. A device that asks for no password and whose prompt ends in `>` gets none | It could otherwise land in the sign-in question, and such a prompt cannot be told from one | Agent |
| Text that the app adds (a paste, a file's path, shared text) joins the draft in the input line. Several lines leave it only by Enter and the confirmation | A line break that moves to the shell runs a command nobody confirmed | Agent |
| A saved password of 8 characters or more is kept out of suggestions, the command history, tab titles, and the command a workspace types, everywhere, and a shorter one only in the tab where it was typed | Short ones such as `root` would hide ordinary commands | Agent |
| Meslo LG S and Cascadia Code are bundled | Termius offers both, and their licences allow it | Agent |

## Parity wave 3: files, snippets, and staying connected (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| While the notification about open connections shows, the phone's processor stays awake | Termius keeps sessions alive in the background. The price is battery while a connection is open | Agent |
| After sleep or a change of network, a connection that does not answer within 5 seconds on a phone and 10 on a computer is closed and connects again | A dead session looked open for half a minute | Agent |
| Starting a forwarding rule with the app is set on each device. A device that already has the vault keeps the rules that start today, and a new one starts none | Every device opened every tunnel, and remote rules collided | Agent |
| In a snippet only `{{name}}` is a variable. `{{.Name}}` and other templates are sent as they are, and `{{!name}}` sends the braces | Docker, kubectl, and Ansible use the same braces | Agent |
| Copying a folder follows the links inside it, each target once, and never back up | Termius copies what the links point to. A loop must not fill the disk | Agent |
| An approval to replace a file, in a transfer or an editor, holds only for the version that was shown. A file that changed since is asked about again, also after a retry | A retry must not overwrite someone else's newer work. The price is a second question for a file that is written in place and was cut off | Agent |
| Copied files can be pasted only while their source tab is open | A clipboard must not hold a connection open | Agent |

## Parity wave 3: hosts, keys, and imports (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| The username of this computer is used only for hosts from its own `~/.ssh/config` | Other imports signed in with a name that nobody chose | Agent |
| What a host takes from its group is stored in fields that only this version reads. A build from before it sees those five settings as off | No version was released before it, so storing everything twice would serve nobody | Agent |
| An editor closes when its entry was deleted on another device, on a phone as on a computer, and what was typed is dropped | Saving would bring a deleted host back with its password | Agent |
| Folded groups are synced in a record of their own | Folding a group must not overwrite settings of another device | Agent |
| A key is replaced only by one that is pasted or read from a file, and without undo | Servers do not know a newly generated key, and undo would have to keep the old private key | Agent |
| An imported session that turns agent forwarding off keeps it off, also in a group that turns it on | Lending the keys to a server is never the result of an import | Agent |
| The vault can wait up to 12 hours before it locks | A working day fits into it | Agent |
| Saved passwords in MobaXterm and SecureCRT files are not imported, and the page says so | It needs code for their encryption, which the cryptography rule does not allow. Open for Shlomi | Agent |
| Cloud accounts that refresh by themselves are read at the start, after an unlock, and every half hour while the app is open | Cloud machines come and go during the day | Agent |
| The account's details are read every 2 minutes instead of every hour while sync runs | The mark for a device that waits for approval is useful only when it is fresh | Agent |

## The Midnight look (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| Midnight separates its parts by shades of the background instead of lines, and on a computer its text, cards, and controls are smaller. The Tildeck and Daylight looks stay as they were | Direction A of the design proposal, for the look that is in its spirit | Shlomi for the direction, Agent for the details |
| In Midnight a dot marks each host with a connected terminal, and the host editor shows the host's icon and name | They are part of direction A | Shlomi for the direction, Agent for the details |
| The light side of Midnight keeps the thin line of a card | White cards on its light page have too little contrast without it | Agent |
| A new installation, without a vault and with untouched settings, starts with Midnight. An existing one keeps its look, Tildeck when it never chose one | Shlomi chose direction A, and a look that nobody asked to change should not change by itself | Agent |
| Tabs in the Windows title bar and new icons are not part of it | The tabs need code of their own in the Windows runner, and Material Symbols are not part of Flutter | Agent |

## Opening and locking the vault, and the key exchange (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| From Android 11 the phone's own code opens the vault as well as a fingerprint or face. Android 7 to 10 stay with biometrics | Android cannot release a key for a single use with the phone's code before version 11 | Shlomi |
| Where biometric unlock was already on, it accepts only biometrics until it is turned off and on, and Settings says so | The rules of a key in the Android Keystore cannot be changed | Agent |
| On Windows the vault can be set never to lock by itself. The choice stays on that computer and does not sync | A phone that is lost must not stay open because of a choice made for a computer | Shlomi |
| The post-quantum key exchange `mlkem768x25519-sha256` is offered first, with one synced switch that is on by default. A connection that fails is never repeated without it | OpenSSH does the same since version 10.0. A silent repeat would let someone on the network force the older exchange | Shlomi for the method, Agent for the rest |

## Shortcuts on the Android home screen (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| A host can have a shortcut on the phone's home screen, under a name that the user writes for it | Everyone who sees the home screen can read the name, so the user chooses it | Shlomi |
| The shortcut holds that name and the random id of the host, and the activity that opens it is closed to other apps | Another app must not be able to start a connection | Agent |
| A tap waits for the unlock and opens a new session. When several shortcuts were tapped before it, the last one counts | It does what a tap in the list of hosts does | Agent |
| A deleted host leaves its shortcut, and a tap then says that the host is not in the vault | Android lets only the user remove a shortcut from the home screen | Agent |

## Device keys and physical security keys (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| A key can be created in the secure hardware of one device: the Android Keystore, or Windows Hello on a computer with a TPM 2.0. Only its public half syncs, and it asks for a fingerprint, a face, or Windows Hello at every connection | A copy of the vault or the master password is then not enough to use the key | Shlomi for the feature, Agent for the details |
| Android phones without a separate security chip keep the key in the processor's protected environment and get the feature too | Most phones have no separate chip, and the key still cannot be copied | Agent |
| Deleting a device key on any device destroys it when the device that holds it is next unlocked. Replacing the vault with an account's vault does not | A deleted key must not stay usable, and a change of vault is not a request to destroy keys | Agent |
| A host whose key is on another device is offered up to three keys of this device, and its saved password when it has one | Servers limit the number of attempts, and the user keeps a way in | Agent |
| Keys on a FIDO2 security key work over USB and NFC on Android and through the prompt of Windows. The choice of a PIN is off by default, and a touch is always required | The same defaults as `ssh-keygen` | Shlomi for the feature, Agent for the details |
| On Android the security key is reached with Yubico's open source library, and the app asks for the NFC permission | Android's own interface for security keys accepts only web domains | Agent |
| Reading `sk` keys uses internal files of `dartssh2` | Its public interface cannot read them, and the lockfile holds the version | Shlomi |
| A connection that such a key signed does not open again by itself, and a forward that starts by itself does not use a security key | It would ask the user for something they did not start | Agent |

## Encrypted session logs (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| Session logs are encrypted with the vault, and the last one of each saved host syncs | It is what Termius does, and a plain log on the disk undid part of what the vault protects | Shlomi for the feature, Agent for the details |
| Recording is off until the user turns it on, on new and existing installations. One that had already turned it on stays on | A log holds everything the terminal shows, so the user chooses it | Shlomi |
| An installation that records without a limit keeps no limit; all others delete logs after 30 days, except bookmarked ones, unless another time was chosen | Deleting cannot be undone, and a log should not stay forever by accident | Agent |
| Plain logs are encrypted at the next unlock, and each plain file is deleted after its encrypted copy was read back and compared. Their age counts from that day | No log is lost, and none that belongs to the vault stays readable outside it | Agent |
| The encrypted logs are no longer in the documents folder. A copy can be saved as text from the menu of a log | An encrypted file is of no use to other programs | Agent |
| One log per host syncs, at most its last 256 KiB. A bookmarked log keeps a record of its own. Logs of servers that are not saved, of local terminals, and from before the update stay on their device | It keeps the vault small and the sync fast | Agent |
| Deleting a host deletes its synced log unless it is bookmarked | A log should not stay behind a host that is gone, and a bookmark says that it matters | Agent |
| There is no separate switch to record without syncing. Open for Shlomi | One switch is simpler | Agent |
| Erasing the vault, or using only the account's vault, deletes the logs on the device | Nothing could open them afterwards | Agent |

## Relay agents (2026-12-25)

| Decision | Why | Who |
|---|---|---|
| A small container next to the machines connects out to the sync server, and the server passes SSH connections to it. No VPN is involved | People who host Tildeck already have the server, and nothing has to be opened in the router | Shlomi for the feature, Agent for the details |
| The sync server learns the address and port of each connection through an agent and writes them to the activity log. It cannot read the connection | It has to know where to send it, and the operator must be able to see what passed through the server | Agent, announced to Shlomi |
| The feature is on by default, and one setting in the admin panel turns it off for everyone. An agent works only for the account that added it | It does nothing until a user adds an agent | Agent |
| An agent opens only the single addresses and ports on its own list. It has no ranges | A stolen token or a hostile server must not open the whole network | Agent |
| Up to 10 agents and 100 open connections for an account, and 300 new ones in 15 minutes | A limit is needed so that one account cannot use up the server, and these are far above normal use | Agent |
| A removed device, a removed agent, a changed password, and a disabled account end open connections within about 15 seconds | They have to work on connections that are already open | Agent |
| SSH, files, and port forwarding go through an agent. Telnet goes through it only behind an SSH jump host, and Mosh not at all | The server would be able to read Telnet, and Mosh needs UDP | Agent |
| A server behind an agent has a trusted host key of its own for that agent. A key already trusted for the same address is compared first | Two networks can use the same address | Agent |
| While the vault is locked, an open connection keeps the device token in memory to connect again. No new connection can be opened | A phone that sleeps would otherwise lose the session at each lock | Agent |

## Teams (2026-12-26)

| Decision | Why | Who |
|---|---|---|
| Teams and shared vaults are built before the first release | He asked to start them now | Shlomi |
| The addition to the security model for teams and shared vaults, and the differences from the first design listed in [teams-design.md](teams-design.md), are approved (2026-12-27) | He answered the list of rules and decisions | Shlomi |
| The app remembers which of the user's own keys was chosen for a shared host, and never a typed password (2026-12-27) | Choosing again at every connection is tedious. An editor could point the host at a machine that receives the password, while a key only signs | Shlomi |
| An editor can set a shared host or group so that every user signs in with their own details, kept in their personal vault. This includes a password, which is sent only to a server with the host key that the user accepted for it (2027-01-01) | One server, and each user has their own key or account on it. The user's own copy of the host key answers the reason not to remember a password | Shlomi |
| Setting the option on a host deletes the password, key, or identity that is set in it. Those of a group stay (2027-01-01) | Otherwise they keep reaching every member for no use. Other hosts use those of the group | Shlomi |
| The operator can turn teams off for the whole server. They are on by default, and turning them off deletes nothing (2026-12-27) | They do nothing until a user creates a team | Shlomi |
| A shared host is named by its vault and its id wherever the app remembers it on a device or in the personal vault, such as pinned hosts, workspaces, and history | The same id can exist in two vaults, and a bare id keeps meaning the personal vault, so nothing stored before changes | Agent |
| A copied host has no group. What its groups gave it is written into the copy | A group with the same name in the other vault could change how the copy connects | Agent |
| A reader's own trusted server keys, and the key a user chose for a shared host, are kept in the personal vault | They belong to the person and sync to their own devices, and a reader cannot write to the shared vault | Agent |
| Hosts and groups can be moved to another vault. Passwords and keys go along unless the user clears them, and a key, identity, or proxy that nothing else uses is deleted from the source (2027-01-01) | A move that leaves things behind makes the user clean up by hand | Shlomi |
| A group moves as it is, with its settings. What it got from the groups above it is written into it. When its name is taken, the user chooses between a new group with a number and merging, and only a merge writes the settings into each host (2027-01-01) | Moving should not change how the group is kept. In a merge, the settings of the other group would apply | Shlomi |
| A move needs the server, and has no undo. Nothing is deleted from the source before the server has all the copies (2027-01-01) | A move that fails must not lose anything | Shlomi |
| A group that is linked to a cloud account moves with the account and its key. Hosts of the account that are in another group stay, and are no longer updated (2027-01-01) | The machines go on arriving where the group is | Shlomi |
| Before such a move, the app reads the account. When it cannot read all of it, nothing moves, and the dialog names the account. The hosts can still be moved without the account (2027-01-01) | The vault knows that a host was deleted, but not which machine it was. Without the reading, deleted hosts would come back | Shlomi |
| A host that was deleted, and whose machine the provider does not show during the move, can come back when the provider shows it again (2027-01-01) | It is rare, such as a disabled Azure subscription, and the host can be deleted again | Shlomi |
| Moving a linked group into a shared vault shows the same warning as linking an account there (2027-01-01) | The team gets the key without anybody typing it | Shlomi |
| In the other vault, a deleted or staying machine is an ordinary deleted record at the id that a refresh would use (2027-01-01) | A refresh decides as before, also in version 0.3.0, and no list of deletions has to be kept | Agent |
| A cloud account can be linked in a shared vault. Editors and managers link, change, refresh, and unlink it. A reader sees the line of the account without its buttons (2027-01-01) | The machines of a team belong in its vault. Editors hold the key in any case, so a limit to managers would only hide buttons | Shlomi |
| The switch of a link that refreshes by itself counts for the whole team, on every open device of an editor or manager (2027-01-01) | The server cannot read the vault, so only a device can refresh. A list that waits for a button gets old | Shlomi |
| Linking an account in a shared vault warns that every member gets the key, and advises a separate key that can only read (2027-01-01) | A key with more rights than needed is easy to share without noticing | Shlomi |
| Removing a person names the cloud accounts whose key has to be replaced at the provider (2027-01-01) | The key goes on working for them until then | Shlomi |
| While only a shared vault is shown, "Cloud account" stands where the import is for the personal vault (2027-01-01) | The import is hidden there | Shlomi |
| A refresh that failed on one device counts as the last refresh for the whole team. The button works at any time (2027-01-01) | The same half hour as in the personal vault, without another rule | Agent |
| A move uses a key, identity, or proxy that the target already has, when it is the same in every detail (2027-01-01) | Moving hosts one after the other would otherwise copy the same key each time | Shlomi |
| History, logs, commands, and workspaces follow a moved host for the user who moves it. Home screen shortcuts do not (2027-01-01) | They point to the host by its vault and id, and only the user's own can be changed | Shlomi |
| A group that was inside another one stands at the top level after a move. In a merge, a host keeps its own port, route, and commands, but takes a user name it does not have, the environment variables, and the look of the terminal from the group there (2027-01-01) | The groups above it stay behind, and the user chose the group to merge into | Agent |
| A key stays in the source while a host that stays offers the keys of the vault through agent forwarding (2027-01-01) | The app cannot tell which key its server needs | Agent |
| Copying a host copies its saved databases and its port forwarding rules too. The passwords of the databases stay behind unless the user ticks them, as with every password of the vault that is copied from (2027-01-01) | A copy should bring the same as a move | Shlomi |
| The user's own sign-in details for a shared host go along when they copy or move it. In the personal vault they become the sign-in of the host. The other members enter theirs again (2027-01-01) | Entering them again is tedious, and only the user's own vault holds them | Shlomi |
| An own password does not go to the personal vault when that vault trusts another host key at the address of the host. In a move, the dialog says that it is deleted (2027-01-01) | An editor could have pointed the host at a server that the user trusts for something else, which would then get the password | Agent |
| The box that saves a database in a shared vault is not ticked, except while changing one that is saved there with its password (2027-01-01) | Sharing a password is a choice of its own | Agent |
| Folded groups and remembered run targets of a shared vault are not stored | They would change the vault for everyone | Agent |

## The title bar on Windows (2026-12-27)

| Decision | Why | Who |
|---|---|---|
| Tildeck draws its own title bar on Windows. The row of tabs is the bar, and the sidebar reaches the top of the window. This replaces the decision of 2026-12-25 to keep the bar of Windows | He asked for a window that is part of the app's design, and chose this over a separate bar above the tabs | Shlomi |
| In Hebrew the buttons of the window are on the left | On the right they would cover the sidebar | Shlomi |
| The bar is code of our own in the Windows runner, without a package | The menu of snap layouts in Windows 11 needs the runner to answer for the maximize button | Agent |

## Import from Termius (2026-12-28)

| Decision | Why | Who |
|---|---|---|
| On Windows, hosts and everything they use are imported from the data of an installed Termius, including the passwords. The key that opens it is read from Windows Credential Manager | Termius has no export, and typing every host again kept people from moving | Shlomi |
| Nothing of Termius is read before its button is pressed, and only passwords that were asked for are stored | Looking for the app's folder is enough to offer the button | Agent |
| A port, a sign-in, and other settings that a host takes from its group in Termius are written into the host, and no group settings are created | An import must not change how hosts that are already in a group sign in | Agent |
| Proxies, a Telnet sign-in beside SSH, FIDO2 keys, and SSH ID are not imported. They are listed with their host | There was no data to check their form against, and a wrong setting is worse than a missing one | Agent |
| The databases are read by code of our own, with the SQLite of Windows for the newer form | The app gets no new library to bundle, and it only ever reads | Agent |

## Settings on every device (2026-12-28)

| Decision | Why | Who |
|---|---|---|
| Language, theme, look, shortcuts, the question before closing a connection, the terminal editor, and how files are shown sync with the vault | A second device should not have to be set up again | Shlomi |
| Folders, programs, sizes of panels, locking, screenshots, session logs, and updates stay with each device | They describe one device, or protect it | Agent |
| Each of them is a record of its own in the vault | When two devices change something at the same time, the newer record wins as a whole. A change of one setting must not take an older theme with it | Agent |
| A device brings what was set on it before only where no device has set it yet | The first device that is updated decides once, and a new device never replaces what was chosen | Agent |
| The time an answer takes is measured by the message that already checks that the server is there | It costs the server nothing more, and it follows the interval that the user chose for it | Agent |

## Usage of a server (2026-12-28)

| Decision | Why | Who |
|---|---|---|
| The CPU, memory, and disk use of a Linux server is shown under the terminal, and a panel shows graphs, processes, and open ports. It is on by default, with a switch in the settings | He found it useful in another app | Shlomi |
| Nothing is installed on the server. A short script runs over the open connection and answers only when the app asks, which it does only while the numbers are on the screen | A server should not work for a terminal nobody looks at | Shlomi for the rule, Agent for the details |
| One channel stays open for the readings instead of a new command every few seconds. When the server has no channel left for files, the readings give up theirs | Servers log every command, and each one starts the login shell. Files matter more than numbers | Agent |
| The app sends nothing to the script before the script says that it runs, and does not try again in a terminal where it did not | On a device that is not a usual server the questions would be typed into another program, or the connection would drop again and again | Agent |
| The panel shows the other disks of the server too, such as `/data` | Data often sits on a second disk | Shlomi |
| The line under the terminal still shows only the disk that holds `/` | The line has room for one | Agent |
| Network drives and boot partitions are not listed, and a ZFS pool is one disk | A network drive that does not answer would hang the readings. A boot partition says nothing about space for data, and datasets share the space of their pool | Agent |
| A process is ended with TERM, and only when its start time is still the one in the list | The number of a process that ended can belong to another one | Agent |
| A tunnel from the list listens only on this device, on the same port when it is free, is not saved, and closes with the terminal | Saved rules already exist for a tunnel that should stay | Agent |
| On a server with Docker, the panel lists the containers by Compose project, with start, stop, restart, the live log, and a terminal inside. Stop and restart ask first. Nothing is deleted, no image is updated, and no Compose file is edited | A small panel for the daily work, not a second Docker manager | Shlomi |
| When the user of the connection may not run Docker, `sudo` is tried only if it needs no password. The app never asks for that password and never keeps it | The password of an administrator is too much to hold for a list | Shlomi |
| A log or a terminal inside a container is one more channel on the connection of the terminal it was opened from. It is not saved in histories or workspaces, and opens again only with Reconnect | It needs no second sign-in. A container found by its id may be gone tomorrow | Agent |
| Actions, logs, and terminals name a container by its id, and an action is never sent twice | A name can pass to another container between two readings | Agent |
| The CPU of a container is its share of the whole machine | It compares with the number above it. Docker counts each core as 100% | Agent |
| A log opens with its last 500 lines | Enough to see what happened, without loading a whole log over a slow line | Agent |
| Clicking a disk scans what fills it, and lists the folders and files from the largest. The scan starts only by a click, can be stopped, runs at the lowest priority, stays on the same disk, and deletes nothing. A folder opens in the files | A mistake in a list of the largest folders could take a server down | Shlomi |
| When `sudo` needs no password, the scan runs with it. Otherwise the list says that some folders could not be read | The same rule as for Docker | Shlomi |
| One scan brings every item above 1/5000 of the used space, and the rest of each folder is one row, Others | A folder opens at once, without another scan, and the answer stays small on a disk with millions of files | Agent |
| The scan goes on when the panel closes, and its list stays until the terminal closes or another scan starts | A large disk takes minutes, and a sheet on a phone closes by a slip | Agent |
| All mounted volumes of the same Btrfs or ZFS disk are scanned too, except `.snapshots`. One that is not under the disk is listed with its full path | They share the space of the disk, and `/home` is often one of them. A snapshot counts the same data again | Agent |

## Connecting to a server (2026-12-28)

| Decision | Why | Who |
|---|---|---|
| The first screen offers connecting to a server, using Tildeck without one, and restoring a backup. The server's address comes first and is checked, and only then the app asks whether to create an account or to sign in | A person who had just set up a server could not tell which choice was theirs, and creating an account was possible only from inside a vault | Shlomi |
| A new device creates the vault and the account together | One master password and one recovery key in one sequence, instead of a vault first and an account later | Shlomi |
| The address always starts with `https://`, and a pasted `http://` is replaced. Only a development build reaches plain HTTP, and only on its own computer | Nothing may work without encryption on the way | Shlomi |
| A device is named by its system, and the name is not asked | One field less, and the name is the one its owner already knows | Shlomi |
| `/api/info` says who can create an account. Open registration without a mail server counts as by invitation | The app asks for an invitation code, or says that the server is closed, before anything is typed | Agent |
| The cloud button shows whether the sync is up to date, working, waiting to send, failing, or not connected, on the phone and in the sidebar | The icon was the same in every state | Shlomi |
| New connection opens the recent hosts with the quick connect form under them | It led to the list of hosts, which looked like nothing had happened | Shlomi |
| After a registration that was not answered, the app says that the account may exist, and keeps the same recovery key for the next try with that email | The server may have created it, and then only the recovery key the user has saved opens it without another device | Agent |

## Releases (2026-12-29)

| Decision | Why | Who |
|---|---|---|
| The release script runs no tests on the computer. It stops unless CI passed on exactly this code | CI tested the code before the merge | Shlomi |

## Time of CI (2026-12-30)

| Decision | Why | Who |
|---|---|---|
| CI takes at most 10 minutes, for a pull request and for a release | A run took 33 to 38 minutes, and a release 42 more | Shlomi |
| A release does not run the tests again | The tests passed on the same code before the merge, and with them a release took 9.6 minutes, too close to the limit | Shlomi |
| The tests of the client are split between jobs that run side by side, and every test still runs. Every job that somebody waits for is stopped after 10 minutes | One job ran all of them one after another. The runners of GitHub stay free for a public repository | Agent |
| A release builds the APK and the Windows client side by side, and still installs and starts the Windows package. Nothing is signed or published before both have passed | The builds waited for each other. The release key is now out of reach of the build | Agent |
| The Android build tools are kept in a cache that only `main` writes, for pull requests and for releases | Downloading them took 4 of the 10 minutes of the APK | Agent |

## Versions to try before a release (2026-12-31)

| Decision | Why | Who |
|---|---|---|
| A version can be made from `main` before a release, or from a pull request before its merge, for Android and Windows | He wants to use a change on his own devices before he approves it | Shlomi |
| It is signed with the release key and installs over the regular app. This replaces the rule that no preview receives the key | A separate app does not hold his hosts and settings | Shlomi |
| A version from `main` is published on GitHub as a Pre-release. A version from a pull request is not published | Code that he did not approve does not belong on the public releases page | Shlomi |
| The server and the relay agent are not part of a test version for now | To be looked at again later | Shlomi |
| Only code that passed CI is built. A pull request must come from this repository and contain the current `main` | The files are signed with the release key, and the tree that is built is the tree that CI tested | Agent |
| The workflow runs on the branch of the pull request, and the job that reads the key checks out `main` | The cache of `main`, which releases restore, stays out of reach of a pull request, and none of its scripts run beside the key. Its workflow file does count, as it always did: whoever can push a branch can use the `release` environment | Agent |
| It is named after the next patch version and keeps the Android build number of the last release | The app then offers the next release as usual, and the last release can be installed back over it | Agent |

## Databases on a server (2026-12-29)

| Decision | Why | Who |
|---|---|---|
| A small database client for PostgreSQL, then MySQL and MariaDB, then Microsoft SQL Server | Many databases run in containers that cannot be reached from outside, and a second program was needed for them | Shlomi |
| It opens in a tab beside the terminal, on the same SSH connection, from the terminal's menu or from a button beside a database container. No port is opened on the server or on the device, and nothing is installed | Any program on the device could use an open port while the tab is open | Shlomi |
| The user, password, and database of a container are filled in from its settings, and the user presses Connect | They already stand in the Compose file on the server | Shlomi |
| The sign-in is saved encrypted and syncs. Deleting a host deletes its databases. For a host of a team it can be saved in the shared vault, for the whole team (2027-01-01; before, it was not saved there) | The database belongs to the host, and goes along when the host is moved | Shlomi |
| Any SQL that the account may run is allowed, changes and deletions too. There is no cell editing, table design, import, export, or backup | A small tool for the daily work | Shlomi |
| Up to 1,000 rows of a result are shown | A large table would not fit in the memory of a phone | Shlomi |
| Of the messages, row counts, and errors of a run, up to 1,000 lines are shown, and always the first error and that it was stopped | A loop in SQL Server sends a line for every round, and the app would freeze on them | Agent |
| Only databases on the server itself and in its containers. A database that demands TLS of its own is refused | The way from the server to another machine would not be encrypted | Shlomi |
| Browsing and the SQL editor have a connection each | A click on a table never breaks a transaction that is open in the editor | Agent |
| A statement is never sent twice. After a drop the tab says that an open transaction is gone, or that the end of a statement is not known | It may have changed data before the connection dropped | Agent |
| Another database of the server opens in the same tab. Closing one asks first when a statement runs or a transaction is open | One tab for each server is easier to find | Agent |
| A page of a table has 200 rows. It is ordered by the chosen column and then by the primary key, and a table without a key shows only its first page | Without a fixed order, rows would repeat or go missing between pages | Agent |
| Databases in containers are offered only when Docker runs on the server itself | A Docker context can point at another machine, whose addresses this server cannot reach | Agent |
| When `docker context inspect` fails, the tab shows Docker's own message and opens no container | Where the containers run is then not known, and the password of a database could go to another machine | Agent |
| The form of a container shows the saved sign-in of the same account when there is one. Another account of the container is saved beside it | The settings of a container never replace what the user saved | Agent |
| Opening a saved database writes nothing. An edit keeps what another device changed meanwhile, and an entry that was deleted there does not come back | It is how hosts and proxies are edited | Agent |
| Locking the vault closes an unfinished sign-in form and keeps an open database | A form holds a password that nothing uses yet | Agent |
| The additions to the security model for an open database are approved (2026-12-29) | He answered the text of the pull request | Shlomi |
| The PostgreSQL connection sends its own first message, so that the time zone of the server stays in force. It is checked at every update of the `postgres` package | The package always asks for a time zone, UTC unless told otherwise, and a row added from Tildeck could get the wrong hour | Shlomi |
| MySQL and MariaDB are one kind of database | They speak the same protocol, and a container that is known only by its port does not tell which one it is | Agent |
| A MySQL container offers its own user, and root when it has none. Without a database of its own it opens `mysql` | The user of the application is the smaller right, and `mysql` is always there and lists the others | Agent |
| Bytes in MySQL are shown as hexadecimal, `0x...` | Identifiers in `BINARY(16)` would be damaged as text. The program of MySQL itself shows them in this way | Agent |
| The `mysql_dart` package is used unchanged, and Tildeck reads the rows on their way to it | The package damages bytes and drops all results but the first when it does not keep everything in memory | Agent |
| Stop sends `KILL QUERY` from a second sign-in, again and again until the statements end. Where a `SLEEP` stands alone, MySQL ends it without an error, so the next statement of the text may still start, and its result is shown | MySQL has no other way to stop a statement without closing the connection | Agent |
| After an error, a warning, or a stop, Tildeck asks MySQL for its warnings | It shows what the server has to say, tells whether a transaction is still open, and takes in a stop that came too late | Agent |
| After each run of the editor, Tildeck asks MySQL which database the connection is in. When a statement chose another one, the name and the tables above the query change with it | The name on the screen is always the database that the next statement runs in. The text can not tell, because a procedure can choose a database too. The question resets `ROW_COUNT()` and `FOUND_ROWS()` between two runs | Shlomi |
| MySQL and MariaDB accounts that sign in with ed25519, PAM, or a socket are told that the method is not supported | No Dart package supports them | Agent |
| Microsoft SQL Server goes through Microsoft's own driver, `go-mssqldb`, although it makes the APK about 23 MB larger and the Windows installer about 2.5 MB | Microsoft maintains it. Writing the protocol ourselves would be a large and risky part of our own | Shlomi |
| There is no library of plugins. What is missing is built into the app | A plugin would run with every right of the app, beside the vault | Shlomi |
| The driver is a library inside the app. Its bytes go through the SSH channel, and it can open no connection of its own | An open port on the device could be used by any program on it | Agent |
| The driver is compiled by a Dart build hook, so building the client needs Go and a C compiler | No binaries are kept in the repository, and tests, Android, and Windows run the same code | Agent |
| SQL Server is asked for a connection without TLS of its own. A server that demands TLS shows its refusal | As with the other databases, SSH encrypts the way to the server | Agent |
| Tildeck names itself to SQL Server as `Tildeck`, not with the name of the device | The driver would send the name of the device | Agent |
| After each run of the editor, Tildeck asks SQL Server for the open transactions and the current database. The question resets `@@ROWCOUNT` and `@@ERROR` between two runs | The driver tells neither, and closing a tab asks first when a transaction is open | Agent |
| When SQL Server does not answer that question, for example after `SET NOEXEC ON`, a transaction counts as open, and the name of the database stays as it was | Closing the tab then asks once too often, and never too seldom. Nothing runs in this mode, and the question is asked again after the run that ends it | Agent |
| A statement of SQL Server that does not stop within four seconds costs the connection, and the tab says so | The driver gives up after five seconds without telling, and the next statement would meet the rest of the old answer | Agent |
| Errors of SQL Server are shown as `sqlcmd` shows them, with number, level, state, and line | They can be looked up as they stand | Agent |

## The look of the phone (2026-12-31)

| Decision | Why | Who |
|---|---|---|
| The phone looks like an iOS app, in its flat form without glass. Only the look changes: no action is added, removed, or moved | He likes the style and does not want to lose or gain functions | Shlomi |
| In Hebrew, saved hosts are connections and open ones are sessions | A saved entry is not always a server | Shlomi |
| Tablets and open foldables keep the look they had | They use the desktop layout, which the change is not about | Agent |
| The font stays Heebo | Apple licenses its font only for its own platforms | Agent |
| The large title does not shrink into the bar when the list scrolls | The search below it stays in place, and there is nothing to keep in step with the scrolling | Agent |
| Beside the title of a list, the button that adds an entry is a plus sign on every phone. Before, it had its text from 400 pixels up | The title stays in the middle | Agent |

## Automatic backups (2027-01-02)

| Decision | Why | Who |
|---|---|---|
| The server makes the backups, not a device | They also run when every device is off, and a synced vault is the same on all of them | Shlomi |
| The user chooses where they go, more than one place if wanted: S3, SFTP, FTP, and WebDAV first, then shared vaults, then Google Drive, OneDrive, and Dropbox | A backup on the same server is lost with it | Shlomi |
| The server keeps the access details of a destination, and whoever controls the server can use them | Without them it could not work alone | Shlomi |
| Once a day when something changed, 30 backups for each destination, which the user can change. An email after two days without a good backup | A quiet vault makes no copies, and nobody finds out about a broken backup on the day they need it | Shlomi |
| Files stay at the destination when it is removed or the account is deleted | They belong to the user | Shlomi |
| Addresses on the server's own network are allowed, without a setting | Many back up to a NAS beside the server | Shlomi |
| `rclone` copies the files, as a program of its own that gets the access details in its environment | It knows all of these services and the ones to come, and nothing is written to a disk | Agent |
| The file has the format of the backup that the app saves | One format to read, and a file from a destination also opens without the server | Agent |
| Restoring offers what was deleted or changed since. Logs, history, relay agents, and sign-in details for shared hosts are in the file and not in the list | They are not what someone looks for after a mistake | Agent |
| A group, a snippet folder, and a known host count as the same when their name or address is the same | A new group with the old name would otherwise appear twice | Agent |
