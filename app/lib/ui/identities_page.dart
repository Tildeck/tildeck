import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'editor_panel.dart';
import 'entry_users.dart';
import 'identity_editor.dart';
import 'item_card.dart';
import 'item_selection.dart';
import 'search_box.dart';

export 'identity_editor.dart' show showIdentityEditor;

class IdentitiesPage extends StatefulWidget {
  const IdentitiesPage({super.key, required this.vault});

  final Vault vault;

  @override
  State<IdentitiesPage> createState() => _IdentitiesPageState();
}

class _IdentitiesPageState extends State<IdentitiesPage> with ItemSelection, EditorPanel {
  Vault get _vault => widget.vault;

  var _query = '';

  List<IdentityEntry> get _shown => [
    for (final identity in _vault.identities)
      if (matchesWords(_query, [identity.name, identity.username, _vault.entry<KeyEntry>(identity.keyId)?.name ?? '']))
        identity,
  ];

  @override
  List<String> get shownIds => [for (final identity in _shown) identity.id];

  @override
  void initState() {
    super.initState();
    reopenUnfinished<IdentityEntry>(_vault, (id) => identityEditor(_vault, id).$2);
  }

  void _open([String? existing]) {
    final (id, editor) = identityEditor(_vault, existing);
    openEditor(id, editor);
  }

  Future<void> _delete(List<IdentityEntry> identities) async {
    final deleted = await deleteEntries(
      context,
      _vault,
      identities,
      nameOf: (identity) => identity.name,
      consequence: AppLocalizations.of(context).deleteUsedIdentity,
    );
    if (deleted && mounted) clearSelection();
  }

  @override
  void deleteSelected() => _delete([
    for (final identity in _vault.identities)
      if (selected.contains(identity.id)) identity,
  ]);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: _vault,
      builder: (context, _) {
        forgetMissing((id) => _vault.entry<IdentityEntry>(id) != null);
        final shown = _shown;
        return endsSelectionFirst(
          besideEditor(
            closed: !_vault.isUnlocked,
            Scaffold(
              appBar: selecting
                  ? selectionAppBar([
                      SelectionAction(
                        'deleteSelected',
                        Icons.delete_outline_rounded,
                        t.deleteAction,
                        deleteSelected,
                        danger: true,
                      ),
                    ])
                  : AppBar(
                      title: Text(t.identitiesTitle),
                      actions: [
                        HeaderAddButton(key: const ValueKey('addIdentity'), label: t.addIdentity, onPressed: _open),
                        const SizedBox(width: 12),
                      ],
                    ),
              body: _vault.identities.isEmpty
                  ? EmptyPage(text: t.noIdentitiesYet)
                  : ListView(
                      padding: listPadding(context),
                      children: [
                        ListSearch(
                          fieldKey: const ValueKey('searchIdentities'),
                          hint: t.searchIdentities,
                          onChanged: (query) => setState(() => _query = query),
                        ),
                        if (shown.isEmpty) Text(t.noMatches, style: TextStyle(color: context.colors.muted)),
                        ItemGrid(children: [for (final identity in shown) _card(t, identity)]),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _card(AppLocalizations t, IdentityEntry identity) => ItemCard(
    tapKey: ValueKey('identity-${identity.name}'),
    icon: Icons.badge_outlined,
    title: identity.name,
    subtitle: Text(
      '${identityCredentials(t, _vault, identity)} · ${t.identityHostCount(_vault.hosts.where((h) => h.identityId == identity.id).length)}',
    ),
    selected: selected.contains(identity.id),
    open: idInPanel == identity.id,
    onTap: () {
      if (!tapSelects(identity.id)) _open(identity.id);
    },
    onLongPress: () => toggleSelected(identity.id),
    trailing: PopupMenuButton<VoidCallback>(
      key: ValueKey('identityMenu-${identity.name}'),
      tooltip: t.moreActions,
      iconSize: 18,
      iconColor: context.colors.muted,
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        PopupMenuItem(value: () => _open(identity.id), child: Text(t.editAction)),
        PopupMenuItem(
          key: const ValueKey('selectItem'),
          value: () => toggleSelected(identity.id),
          child: Text(t.selectAction),
        ),
        PopupMenuItem(
          key: const ValueKey('deleteIdentity'),
          value: () => _delete([identity]),
          child: Text(t.deleteAction),
        ),
      ],
    ),
  );
}

String identityCredentials(AppLocalizations t, Vault vault, IdentityEntry identity) {
  final key = vault.entry<KeyEntry>(identity.keyId);
  final how = [
    if (key != null) t.identityWithKey(key.name),
    if (identity.password != null) t.identityWithPassword,
    if (key == null && identity.password == null) t.identityAsksPassword,
  ];
  return [identity.username, ...how].join(', ');
}
