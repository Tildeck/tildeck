import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import 'undo.dart';

class EntryUsersList extends StatelessWidget {
  const EntryUsersList({super.key, required this.users});

  final EntryUsers users;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (title, names) in [
          (t.hostsTitle, users.hosts),
          (t.usedByGroups, users.groups),
          (t.identitiesTitle, users.identities),
          (t.forwardsTitle, users.forwards),
        ])
          if (names.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: names.length == 1 ? '$title: ' : '$title (${names.length}): ',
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

Future<bool> confirmDeletingUsed(
  BuildContext context,
  Vault vault,
  Set<String> ids, {
  required String name,
  required String consequence,
}) async {
  final users = EntryUsers.of(vault, ids);
  if (users.isEmpty) return true;
  final t = AppLocalizations.of(context);
  final several = ids.length > 1;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(several ? t.deleteSeveralTitle(ids.length) : t.deleteUsedTitle(name)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(several ? t.deleteSeveralIntro : t.deleteUsedIntro),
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
          key: const ValueKey('deleteUsed'),
          style: FilledButton.styleFrom(backgroundColor: context.colors.danger),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.deleteAction),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

Future<bool> deleteEntries<E extends VaultEntry>(
  BuildContext context,
  Vault vault,
  List<E> entries, {
  required String Function(E entry) nameOf,
  required String consequence,
}) async {
  if (entries.isEmpty) return false;
  final t = AppLocalizations.of(context);
  final name = nameOf(entries.first);
  final ids = {for (final entry in entries) entry.id};
  final sure = await confirmDeletingUsed(context, vault, ids, name: name, consequence: consequence);
  if (!sure || !context.mounted) return false;
  final show = undoOf(context);
  show(
    entries.length == 1 ? t.entryDeleted(name) : t.entriesDeleted(entries.length),
    await changeForNow(vault, deleting: entries),
  );
  return true;
}
