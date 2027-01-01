import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../platform/host_shortcuts.dart';
import '../ssh/ssh_command.dart';
import '../vault/host_folders.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/tags.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'device_key.dart' show keyLabel;
import 'entry_users.dart';
import 'file_texts.dart';
import 'group_dialogs.dart';
import 'identities_page.dart';
import 'move_to_vault.dart' show moveToVaultIcon;
import 'name_dialog.dart';
import 'tags.dart';
import 'undo.dart';

enum HostAction {
  connect,
  connectSsh,
  connectTelnet,
  files,
  logs,
  ownSignIn,
  edit,
  select,
  move,
  duplicate,
  copyToVault,
  moveToVault,
  homeScreen,
  copyCommand,
  copyLink,
  delete,
}

List<PopupMenuEntry<HostAction>> hostMenu(
  AppLocalizations t,
  HostEntry host, {
  required bool files,
  required bool logs,
  bool changes = true,
  bool copies = false,
  bool ownSignIn = false,
}) => [
  if (host.telnet == null)
    PopupMenuItem(
      key: const ValueKey('hostConnect'),
      value: HostAction.connect,
      child: MenuLabel(Icons.play_arrow_rounded, t.connectButton),
    )
  else ...[
    PopupMenuItem(
      key: const ValueKey('hostConnectSsh'),
      value: HostAction.connectSsh,
      child: MenuLabel(Icons.play_arrow_rounded, t.connectWith('SSH')),
    ),
    PopupMenuItem(
      key: const ValueKey('hostConnectTelnet'),
      value: HostAction.connectTelnet,
      child: MenuLabel(Icons.play_arrow_rounded, t.connectWith('Telnet')),
    ),
  ],
  if (files && host.isSsh)
    PopupMenuItem(
      key: const ValueKey('hostFiles'),
      value: HostAction.files,
      child: MenuLabel(Icons.folder_outlined, t.filesTitle),
    ),
  if (logs)
    PopupMenuItem(
      key: const ValueKey('hostLogs'),
      value: HostAction.logs,
      child: MenuLabel(Icons.article_outlined, t.logsTitle),
    ),
  const PopupMenuDivider(),
  if (ownSignIn)
    PopupMenuItem(
      key: const ValueKey('hostOwnSignIn'),
      value: HostAction.ownSignIn,
      child: MenuLabel(Icons.badge_outlined, t.mySignInDetails),
    ),
  if (changes)
    PopupMenuItem(
      key: const ValueKey('hostEdit'),
      value: HostAction.edit,
      child: MenuLabel(Icons.edit_outlined, t.editAction),
    ),
  PopupMenuItem(
    key: const ValueKey('hostSelect'),
    value: HostAction.select,
    child: MenuLabel(Icons.check_circle_outline_rounded, t.selectAction),
  ),
  if (changes) ...[
    PopupMenuItem(
      key: const ValueKey('hostMove'),
      value: HostAction.move,
      child: MenuLabel(Icons.drive_file_move_outlined, t.moveToGroup),
    ),
    PopupMenuItem(
      key: const ValueKey('hostDuplicate'),
      value: HostAction.duplicate,
      child: MenuLabel(Icons.copy_rounded, t.duplicateAction),
    ),
  ],
  if (copies) ...[
    PopupMenuItem(
      key: const ValueKey('hostCopyToVault'),
      value: HostAction.copyToVault,
      child: MenuLabel(Icons.content_copy_rounded, t.copyToVault),
    ),
    PopupMenuItem(
      key: const ValueKey('hostMoveToVault'),
      value: HostAction.moveToVault,
      child: MenuLabel(moveToVaultIcon, t.moveToVault),
    ),
  ],
  if (hostShortcutsSupported)
    PopupMenuItem(
      key: const ValueKey('hostHomeScreen'),
      value: HostAction.homeScreen,
      child: MenuLabel(Icons.add_to_home_screen_rounded, t.addToHomeScreen),
    ),
  if (host.isSsh) ...[
    const PopupMenuDivider(),
    PopupMenuItem(
      key: const ValueKey('hostCopyCommand'),
      value: HostAction.copyCommand,
      child: MenuLabel(Icons.terminal_rounded, t.copySshCommand),
    ),
    PopupMenuItem(
      key: const ValueKey('hostCopyLink'),
      value: HostAction.copyLink,
      child: MenuLabel(Icons.link_rounded, t.copySshLink),
    ),
  ],
  if (changes) ...[
    const PopupMenuDivider(),
    PopupMenuItem(key: const ValueKey('hostDelete'), value: HostAction.delete, child: MenuLabel.delete(t.deleteAction)),
  ],
];

SshAddress _addressOf(Vault vault, HostEntry host) {
  final effective = withInheritedAddress(vault, host);
  return SshAddress(host: effective.host, port: effective.port, username: effective.username);
}

String? sshCommandFor(Vault vault, HostEntry host) => sshCommand(
  _addressOf(vault, host),
  jumps: [for (final hop in jumpChainOf(vault, host).reversed) _addressOf(vault, hop)],
);

String sshLinkFor(Vault vault, HostEntry host) => sshLink(_addressOf(vault, host));

Future<void> copyForHost(BuildContext context, String? text) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  if (text == null) {
    messenger.showSnackBar(SnackBar(content: Text(t.noSshCommand)));
    return;
  }
  await Clipboard.setData(ClipboardData(text: text));
  messenger.showSnackBar(SnackBar(content: Text(t.copiedText(text))));
}

Future<void> addHostToHomeScreen(BuildContext context, HostPlace place) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void refuse() => messenger.showSnackBar(SnackBar(content: Text(t.homeScreenTakesNoShortcuts)));
  if (!await HostShortcuts.available()) return refuse();
  if (!context.mounted) return;
  final name = await showNameDialog(
    context,
    title: t.addToHomeScreen,
    label: t.homeScreenName,
    help: t.homeScreenNameHelp,
  );
  if (name == null) return;
  if (!await HostShortcuts.pin(hostId: place.vault.refTo(place.host.id), name: name)) refuse();
}

Future<void> _change(
  BuildContext context,
  Vault vault,
  List<HostEntry> hosts,
  HostEntry Function(HostEntry host) edit,
  String Function(AppLocalizations t, int count) message,
) async {
  final latest = latestOf(vault, hosts);
  if (latest.isEmpty) return;
  final show = undoOf(context);
  final text = message(AppLocalizations.of(context), latest.length);
  show(text, await changeForNow(vault, entries: latest.map(edit)));
}

Future<void> moveHosts(BuildContext context, Vault vault, List<HostEntry> hosts, String group) => _change(
  context,
  vault,
  [
    for (final h in latestOf(vault, hosts))
      if (canonicalGroup(h.group) != group) h,
  ],
  (host) => host.copyWith(group: group),
  (t, count) => group.isEmpty ? t.hostsMovedOut(count) : t.hostsMoved(count, group),
);

Future<void> moveHostsWithDialog(BuildContext context, Vault vault, List<HostEntry> hosts) async {
  final group = await showGroupPicker(context, vault, title: AppLocalizations.of(context).moveHostsTitle(hosts.length));
  if (group != null && context.mounted) await moveHosts(context, vault, hosts, group);
}

Future<void> addTagsWithDialog(BuildContext context, Vault vault, List<HostEntry> hosts) async {
  final tags = await showDialog<List<String>>(
    context: context,
    builder: (_) => _AddTagsDialog(known: tagCounts(vault).keys.toList(), hosts: hosts.length),
  );
  if (tags == null || tags.isEmpty || !context.mounted) return;
  await _change(
    context,
    vault,
    hosts,
    (host) => host.copyWith(tags: tags.fold<List<String>>(host.tags, withTag)),
    (t, count) => t.hostsTagged(count),
  );
}

class _AddTagsDialog extends StatefulWidget {
  const _AddTagsDialog({required this.known, required this.hosts});

  final List<String> known;
  final int hosts;

  @override
  State<_AddTagsDialog> createState() => _AddTagsDialogState();
}

class _AddTagsDialogState extends State<_AddTagsDialog> {
  final _field = GlobalKey<TagsFieldState>();
  var _tags = const <String>[];

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.addTagsTitle(widget.hosts)),
      content: SizedBox(
        width: 360,
        child: TagsField(
          key: _field,
          known: widget.known,
          tags: _tags,
          autofocus: true,
          onChanged: (tags) => setState(() => _tags = tags),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmTags'),
          onPressed: () {
            _field.currentState!.takeTyped();
            Navigator.pop(context, _tags);
          },
          child: Text(t.save),
        ),
      ],
    );
  }
}

Future<void> setSignInWithDialog(BuildContext context, Vault vault, List<HostEntry> hosts) async {
  final chosen = await showDialog<VaultEntry>(
    context: context,
    builder: (_) => _SignInChooser(vault: vault, hosts: hosts.length),
  );
  if (chosen == null || !context.mounted) return;
  bool? Function()? withTheVaultsSignIn(HostEntry host) => signsInAsTheUser(vault, host) ? () => false : null;
  await _change(
    context,
    vault,
    [
      for (final h in hosts)
        if (h.isSsh) h,
    ],
    (host) => chosen is KeyEntry
        ? host.copyWith(
            auth: HostAuth.key,
            keyId: () => chosen.id,
            identityId: () => null,
            ownSignIn: withTheVaultsSignIn(host),
          )
        : host.copyWith(identityId: () => chosen.id, ownSignIn: withTheVaultsSignIn(host)),
    (t, count) => t.hostsSignInSet(count),
  );
}

Future<void> offerIdentityToHostsLikeIt(
  BuildContext context,
  Vault vault,
  String identityId, {
  required String except,
}) async {
  final identity = vault.entry<IdentityEntry>(identityId)!;
  final hosts = [
    for (final host in vault.hosts)
      if (host.id != except && host.isSsh && host.identityId == null && !signsInAsTheUser(vault, host))
        if ((host.username.trim(), host.password, host.auth == HostAuth.key ? host.keyId : null) ==
            (identity.username, identity.password, identity.keyId))
          host,
  ];
  if (hosts.isEmpty) return;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (context) {
      final t = AppLocalizations.of(context);
      return AlertDialog(
        title: Text(t.sameSignInTitle(hosts.length)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(joinedNames([for (final host in hosts) host.name])),
                const SizedBox(height: 10),
                Text(t.sameSignInBody(identity.name)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.sameSignInKeep)),
          FilledButton(
            key: const ValueKey('useIdentityToo'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.sameSignInUse),
          ),
        ],
      );
    },
  );
  if (accepted != true || !context.mounted) return;
  await _change(
    context,
    vault,
    hosts,
    (host) => host.copyWith(identityId: () => identityId),
    (t, count) => t.hostsSignInSet(count),
  );
}

class _SignInChooser extends StatelessWidget {
  const _SignInChooser({required this.vault, required this.hosts});

  final Vault vault;
  final int hosts;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.setSignInTitle(hosts)),
      content: SizedBox(
        width: 380,
        child: vault.keys.isEmpty && vault.identities.isEmpty
            ? Text(t.noKeysOrIdentities)
            : ListView(
                shrinkWrap: true,
                children: [
                  for (final identity in vault.identities)
                    ListTile(
                      key: ValueKey('signInWith-${identity.id}'),
                      leading: const Icon(Icons.badge_outlined),
                      title: Text(identity.name),
                      subtitle: Text(identityCredentials(t, vault, identity)),
                      onTap: () => Navigator.pop(context, identity),
                    ),
                  for (final key in vault.keys)
                    ListTile(
                      key: ValueKey('signInWith-${key.id}'),
                      leading: const Icon(Icons.key_rounded),
                      title: Text(keyLabel(t, key)),
                      subtitle: key.keyType == null ? null : Text(key.keyType!),
                      onTap: () => Navigator.pop(context, key),
                    ),
                ],
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel))],
    );
  }
}

Future<List<HostEntry>> duplicateHosts(BuildContext context, Vault vault, List<HostEntry> hosts) async {
  final t = AppLocalizations.of(context);
  final copies = [
    for (final host in hosts) host.copyWith(id: vault.newId(), name: t.copyName(host.name), createdAt: DateTime.now()),
  ];
  await vault.putAll(copies);
  return copies;
}

Future<bool> deleteHosts(BuildContext context, Vault vault, List<HostEntry> hosts) async {
  final t = AppLocalizations.of(context);
  final name = hosts.length == 1 ? hosts.single.name : t.hostsCounted(hosts.length);
  final ids = {for (final h in hosts) h.id};
  if (hosts.isEmpty) return false;
  if (!await confirmDeletingUsed(context, vault, ids, name: name, consequence: t.deleteUsedConnection)) return false;
  if (!context.mounted) return false;
  final show = undoOf(context);
  final takeBack = await changeForNow(vault, deleting: hosts);
  show(hosts.length == 1 ? t.hostDeleted : t.hostsDeleted(hosts.length), takeBack);
  return true;
}
