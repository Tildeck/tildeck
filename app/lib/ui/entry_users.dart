import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import 'copy_to_vault.dart';
import 'file_texts.dart';
import 'item_selection.dart';
import 'undo.dart';

typedef EntryPlace<E extends VaultEntry> = ({Vault vault, E entry});

bool mayCopyToVault(EntryPlace<VaultEntry> place) => mayCopyFrom(place.vault) && SharedVault.canHold(place.entry);

SelectionAction? copySelectedToVault(BuildContext context, List<EntryPlace<VaultEntry>> places) {
  final from = places.firstOrNull?.vault;
  if (from == null || !places.every((place) => place.vault == from && mayCopyToVault(place))) return null;
  return SelectionAction(
    'copyToVaultSelected',
    Icons.content_copy_rounded,
    AppLocalizations.of(context).copyToVault,
    () => copyToVaultWithDialog(context, from, [for (final place in places) place.entry]),
  );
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
                    TextSpan(text: joinedNames(names)),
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
}) => _confirmDeleting(context, EntryUsers.of(vault, ids), count: ids.length, name: name, consequence: consequence);

Future<bool> _confirmDeleting(
  BuildContext context,
  EntryUsers users, {
  required int count,
  required String name,
  required String consequence,
}) async {
  if (users.isEmpty) return true;
  final t = AppLocalizations.of(context);
  final several = count > 1;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(several ? t.deleteSeveralTitle(count) : t.deleteUsedTitle(name)),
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
  List<EntryPlace<E>> places, {
  required String Function(E entry) nameOf,
  required String consequence,
}) async {
  if (places.isEmpty) return false;
  final t = AppLocalizations.of(context);
  final name = nameOf(places.first.entry);
  final users = EntryUsers.inAll([
    for (final vault in {for (final place in places) place.vault})
      EntryUsers.of(vault, {
        for (final place in places)
          if (place.vault == vault) place.entry.id,
      }),
  ]);
  final sure = await _confirmDeleting(context, users, count: places.length, name: name, consequence: consequence);
  if (!sure || !context.mounted) return false;
  final show = undoOf(context);
  show(places.length == 1 ? t.entryDeleted(name) : t.entriesDeleted(places.length), await deleteFromVaults(places));
  return true;
}
