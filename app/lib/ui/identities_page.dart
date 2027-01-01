import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/shown_vaults.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'action_menu.dart';
import 'copy_to_vault.dart';
import 'editor_panel.dart';
import 'entry_users.dart';
import 'identity_editor.dart';
import 'item_card.dart';
import 'item_selection.dart';
import 'search_box.dart';
import 'vault_switcher.dart';

export 'identity_editor.dart' show showIdentityEditor;

typedef IdentityPlace = EntryPlace<IdentityEntry>;

class IdentitiesPage extends StatefulWidget {
  const IdentitiesPage({super.key, required this.vault});

  final PersonalVault vault;

  @override
  State<IdentitiesPage> createState() => _IdentitiesPageState();
}

class _IdentitiesPageState extends State<IdentitiesPage> with ItemSelection, EditorPanel {
  PersonalVault get _vault => widget.vault;
  ShownVaults get _shownVaults => ShownVaults.of(_vault);

  var _query = '';

  static String _idOf(IdentityPlace place) => place.vault.refTo(place.entry.id);

  List<IdentityPlace> get _identities => [
    for (final vault in _shownVaults.all)
      for (final identity in vault.identities) (vault: vault, entry: identity),
  ];

  List<IdentityPlace> get _shown => [
    for (final place in _identities)
      if (place case (:final vault, entry: final identity)
          when matchesWords(_query, [
            identity.name,
            identity.username,
            vault.entry<KeyEntry>(identity.keyId)?.name ?? '',
          ]))
        place,
  ];

  List<IdentityPlace> get _selectedIdentities => [
    for (final place in _identities)
      if (selected.contains(_idOf(place))) place,
  ];

  @override
  List<String> get shownIds => [
    for (final place in _shown)
      if (place.vault.takesChanges) _idOf(place),
  ];

  @override
  void initState() {
    super.initState();
    reopenUnfinished<IdentityEntry>(_vault, _open);
  }

  void _open(Vault vault, String id) => openEditor(vault.refTo(id), identityEditor(vault, id).$2, vault: vault);

  void _add(Vault vault) {
    final (id, editor) = identityEditor(vault, null, null, _add);
    openEditor(vault.refTo(id), editor, vault: vault);
  }

  Future<void> _delete(List<IdentityPlace> identities) async {
    final deleted = await deleteEntries(
      context,
      identities,
      nameOf: (identity) => identity.name,
      consequence: AppLocalizations.of(context).deleteUsedIdentity,
    );
    if (deleted && mounted) clearSelection();
  }

  @override
  void deleteSelected() => _delete(_selectedIdentities);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_vault, _shownVaults]),
      builder: (context, _) {
        final changeable = {
          for (final place in _identities)
            if (place.vault.takesChanges) _idOf(place),
        };
        forgetMissing(changeable.contains);
        final forNewIdentities = _shownVaults.forNewEntries;
        final shown = _shown;
        return endsSelectionFirst(
          besideEditor(
            closed: !_vault.isUnlocked,
            Scaffold(
              appBar: selecting
                  ? selectionAppBar([
                      ?copySelectedToVault(context, _selectedIdentities),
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
                        HeaderAddButton(
                          key: const ValueKey('addIdentity'),
                          label: t.addIdentity,
                          onPressed: forNewIdentities == null ? null : () => _add(forNewIdentities),
                        ),
                        const SizedBox(width: 12),
                      ],
                    ),
              body: withVaultSwitcher(
                _vault,
                _identities.isEmpty && _query.isEmpty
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
                          ItemGrid(children: [for (final place in shown) _card(t, place)]),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _card(AppLocalizations t, IdentityPlace place) {
    final (:vault, entry: identity) = place;
    final id = _idOf(place), changeable = vault.takesChanges;
    final hostCount = EntryUsers.of(vault, {identity.id}).hosts.length;
    return ItemCard(
      tapKey: ValueKey('identity-${identity.name}'),
      icon: Icons.badge_outlined,
      title: identity.name,
      subtitle: withVaultBadge(
        vault,
        Text('${identityCredentials(t, vault, identity)} · ${t.identityHostCount(hostCount)}'),
      ),
      selected: selected.contains(id),
      open: idInPanel == id,
      onTap: !changeable
          ? null
          : () {
              if (!tapSelects(id)) _open(vault, identity.id);
            },
      onLongPress: changeable ? () => toggleSelected(id) : null,
      trailing: changeable ? _menu(t, place) : null,
    );
  }

  Widget _menu(AppLocalizations t, IdentityPlace place) => ActionMenuButton<VoidCallback>(
    key: ValueKey('identityMenu-${place.entry.name}'),
    tooltip: t.moreActions,
    iconSize: 18,
    iconColor: context.colors.muted,
    onSelected: (run) => run(),
    itemBuilder: (_) => [
      PopupMenuItem(
        value: () => _open(place.vault, place.entry.id),
        child: MenuLabel(Icons.edit_outlined, t.editAction),
      ),
      if (mayCopyToVault(place))
        PopupMenuItem(
          key: const ValueKey('identityCopyToVault'),
          value: () => copyToVaultWithDialog(context, place.vault, [place.entry]),
          child: MenuLabel(Icons.content_copy_rounded, t.copyToVault),
        ),
      PopupMenuItem(
        key: const ValueKey('selectItem'),
        value: () => toggleSelected(_idOf(place)),
        child: MenuLabel(Icons.check_circle_outline_rounded, t.selectAction),
      ),
      PopupMenuItem(
        key: const ValueKey('deleteIdentity'),
        value: () => _delete([place]),
        child: MenuLabel.delete(t.deleteAction),
      ),
    ],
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
