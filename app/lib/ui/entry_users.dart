import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'undo.dart';

class EntryUsers {
  const EntryUsers({required this.hosts, required this.groups, this.identities = const []});

  factory EntryUsers.ofKey(Vault vault, String id) => EntryUsers(
    hosts: [
      for (final h in vault.hosts)
        if (h.keyId == id) h.name,
    ],
    groups: [
      for (final g in vault.groups)
        if (g.keyId == id) g.name,
    ],
    identities: [
      for (final i in vault.identities)
        if (i.keyId == id) i.name,
    ],
  );

  factory EntryUsers.ofIdentity(Vault vault, String id) => EntryUsers(
    hosts: [
      for (final h in vault.hosts)
        if (h.identityId == id) h.name,
    ],
    groups: [
      for (final g in vault.groups)
        if (g.identityId == id) g.name,
    ],
  );

  final List<String> hosts;
  final List<String> groups;
  final List<String> identities;

  bool get isEmpty => hosts.isEmpty && groups.isEmpty && identities.isEmpty;

  List<(String, List<String>)> sections(AppLocalizations t) => [
    if (hosts.isNotEmpty) (t.hostsTitle, hosts),
    if (groups.isNotEmpty) (t.usedByGroups, groups),
    if (identities.isNotEmpty) (t.identitiesTitle, identities),
  ];
}

class EntryUsersList extends StatelessWidget {
  const EntryUsersList({super.key, required this.users});

  final EntryUsers users;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (title, names) in users.sections(t))
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$title: ',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  TextSpan(text: [for (final name in names) '\u2068$name\u2069'].join(', ')),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> deleteUsedEntry(
  BuildContext context,
  Vault vault,
  VaultEntry entry, {
  required String name,
  required EntryUsers users,
  required String consequence,
}) async {
  final t = AppLocalizations.of(context);
  if (!users.isEmpty) {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.deleteUsedTitle(name)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(t.deleteUsedIntro),
                const SizedBox(height: 10),
                EntryUsersList(key: const ValueKey('usedBy'), users: users),
                const SizedBox(height: 6),
                Text(consequence),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('deleteAnyway'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.deleteAction),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
  }
  await deleteWithUndo(context, vault, entry, t.entryDeleted(name));
}
