import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/copy_between_vaults.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'file_texts.dart';
import 'form_section.dart';

class NamedEntries extends StatelessWidget {
  const NamedEntries(this.entries, {super.key, this.nameOf = entryNameOf});

  final List<VaultEntry> entries;
  final String Function(VaultEntry entry) nameOf;

  @override
  Widget build(BuildContext context) {
    final names = <IconData, List<String>>{};
    for (final entry in entries) {
      (names[entryIconOf(entry)] ??= []).add(nameOf(entry));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final MapEntry(key: icon, value: names) in names.entries) NamedLine(icon, joinedNames(names))],
    );
  }
}

class NamedLine extends StatelessWidget {
  const NamedLine(this.icon, this.names, {super.key});

  final IconData icon;
  final String names;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: context.colors.brand),
        const SizedBox(width: 12),
        Expanded(child: Text(names)),
      ],
    ),
  );
}

class SecretTile extends StatelessWidget {
  const SecretTile({
    super.key,
    required this.secret,
    required this.entry,
    required this.ticked,
    required this.onChanged,
    this.nameOf = entryNameOf,
    this.warning,
  });

  final EntrySecret secret;
  final VaultEntry entry;
  final bool ticked;
  final ValueChanged<bool?>? onChanged;
  final String Function(VaultEntry entry) nameOf;
  final String? warning;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final help = switch (entry) {
      KeyEntry() => t.copyPrivateKeyHelp,
      ProxyEntry() => t.copyProxyPasswordHelp,
      _ => null,
    };
    return CheckboxListTile(
      key: ValueKey('copySecret-${secret.kind.name}-${secret.entryId}'),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      secondary: Icon(entryIconOf(entry), size: 20, color: context.colors.muted),
      title: Text(secretNameOf(t, secret, entry, nameOf: nameOf)),
      subtitle: switch ((warning, help)) {
        (final warning?, _) => Text(warning, style: TextStyle(color: context.colors.danger)),
        (_, final help?) => Text(help),
        _ => null,
      },
      value: ticked,
      onChanged: onChanged,
    );
  }
}

List<Widget> linesUnder(String title, List<String> lines) => [
  if (lines.isNotEmpty) FormSectionTitle(title),
  for (final line in lines) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(line)),
];

String secretNameOf(
  AppLocalizations t,
  EntrySecret secret,
  VaultEntry entry, {
  String Function(VaultEntry entry) nameOf = entryNameOf,
}) {
  final name = joinedNames([nameOf(entry)]);
  return switch (secret.kind) {
    SecretKind.password => t.copyPasswordOf(name),
    SecretKind.telnetPassword => t.copyTelnetPasswordOf(name),
    SecretKind.privateKey when (entry as KeyEntry).passphrase != null => t.copyPrivateKeyWithPassphraseOf(name),
    SecretKind.privateKey => t.copyPrivateKeyOf(name),
  };
}

String leftOutReason(AppLocalizations t, VaultEntry entry, String hosts) {
  final name = joinedNames([entryNameOf(entry)]);
  return switch (entry) {
    KeyEntry(deviceKey: _?) => t.copyLeftOutDeviceKey(name),
    RelayEntry() => t.copyLeftOutRelay(name, hosts),
    CloudLinkEntry() => t.copyLeftOutCloud(name, hosts),
    _ => t.copyLeftOutSecurityKey(name),
  };
}

String entryNameOf(VaultEntry entry) => switch (entry) {
  HostEntry(:final name) ||
  GroupEntry(:final name) ||
  KeyEntry(:final name) ||
  IdentityEntry(:final name) ||
  ProxyEntry(:final name) ||
  RelayEntry(:final name) ||
  SnippetEntry(:final name) ||
  SnippetFolderEntry(:final name) ||
  WorkspaceEntry(:final name) ||
  PortForwardEntry(:final name) ||
  DatabaseEntry(database: final name) => name,
  KnownHostEntry(:final address, :final port) => '$address:$port',
  FavoriteFolderEntry(:final path) => path,
  CloudLinkEntry(:final provider) => provider.title,
  UnknownEntry(data: {'name': final String name}) => name,
  _ => entry.type,
};

String Function(VaultEntry entry) namesIn(Vault vault) =>
    (entry) => switch (entry) {
      DatabaseEntry(:final username, :final hostId, :final database, :final kind, :final port) =>
        '$username@${vault.entry<HostEntry>(hostId)?.name ?? ''}/$database '
            '(${entry.isInContainer ? entry.container : '${kind.title} $port'})',
      CloudLinkEntry(:final provider, :final groupId) =>
        '${provider.title} (${vault.entry<GroupEntry>(groupId)?.name ?? ''})',
      _ => entryNameOf(entry),
    };

IconData entryIconOf(VaultEntry entry) => switch (entry) {
  HostEntry() => Icons.dns_outlined,
  GroupEntry() => Icons.folder_outlined,
  KeyEntry() => Icons.key_outlined,
  IdentityEntry() => Icons.badge_outlined,
  SnippetEntry() => Icons.code_rounded,
  PortForwardEntry() => Icons.swap_horiz_rounded,
  DatabaseEntry() => Icons.storage_rounded,
  CloudLinkEntry() => Icons.cloud_outlined,
  _ => Icons.alt_route_rounded,
};
