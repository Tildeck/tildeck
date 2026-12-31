import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/shown_vaults.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart';
import 'item_card.dart';
import 'item_selection.dart';
import 'undo.dart';
import 'vault_switcher.dart';

typedef _TrustedKey = ({Vault vault, KnownHostEntry entry, Vault keptIn, VaultEntry record});

class KnownHostsPage extends StatefulWidget {
  const KnownHostsPage({super.key, required this.vault});

  final PersonalVault vault;

  @override
  State<KnownHostsPage> createState() => _KnownHostsPageState();
}

class _KnownHostsPageState extends State<KnownHostsPage> with ItemSelection {
  PersonalVault get _vault => widget.vault;
  ShownVaults get _shownVaults => ShownVaults.of(_vault);

  String _query = '';

  List<_TrustedKey> get _all => [
    for (final vault in _shownVaults.all) ...[
      for (final entry in vault.knownHosts) (vault: vault, entry: entry, keptIn: vault, record: entry),
      if (vault is SharedVault)
        for (final own in _vault.readerKnownHosts)
          if (own.vault == vault.vaultId)
            (
              vault: vault,
              entry: KnownHostEntry(
                id: own.id,
                host: own.host,
                port: own.port,
                keyType: own.keyType,
                fingerprint: own.fingerprint,
              ),
              keptIn: _vault,
              record: own,
            ),
    ],
  ];

  List<_TrustedKey> get _shown {
    final query = _query.trim().toLowerCase();
    return [
      for (final key in _all)
        if (_address(key.entry).toLowerCase().contains(query)) key,
    ]..sort((a, b) => _address(a.entry).compareTo(_address(b.entry)));
  }

  static String _idOf(_TrustedKey key) => key.keptIn.refTo(key.record.id);

  static bool _mayRemove(_TrustedKey key) => key.keptIn.takesChanges;

  static bool _isOnlyMine(_TrustedKey key) => key.keptIn != key.vault;

  @override
  List<String> get shownIds => [
    for (final key in _shown)
      if (_mayRemove(key)) _idOf(key),
  ];

  Future<void> _remove(List<_TrustedKey> keys) async {
    if (keys.isEmpty) return;
    final show = undoOf(context);
    final message = AppLocalizations.of(context).knownHostsRemoved(keys.length);
    show(message, await deleteFromVaults([for (final key in keys) (vault: key.keptIn, entry: key.record)]));
    if (mounted) clearSelection();
  }

  @override
  void deleteSelected() => _remove([
    for (final key in _all)
      if (selected.contains(_idOf(key))) key,
  ]);

  static bool _mayAddAsHost(_TrustedKey key) {
    final (:vault, :entry, keptIn: _, record: _) = key;
    final isSaved = vault.hosts.any(
      (h) =>
          h.isSsh &&
          h.host.toLowerCase() == entry.address.toLowerCase() &&
          withInheritedAddress(vault, h).port == entry.port &&
          isReachedThrough(vault, h, entry.agentId),
    );
    return vault.takesChanges && !isSaved && (entry.agentId == null || _relayOf(vault, entry) != null);
  }

  Future<void> _addAsHost(Vault vault, KnownHostEntry entry) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HostEditorPage(
        vault: vault,
        template: HostEntry(
          id: vault.newId(),
          name: entry.address,
          host: entry.address,
          port: entry.port,
          proxyId: _relayOf(vault, entry)?.id,
          ownPort: entry.port != 22,
          username: '',
        ),
      ),
    ),
  );

  static String _address(KnownHostEntry e) => e.port == 22 ? e.address : '${e.address}:${e.port}';

  static String _name(KnownHostEntry e) => e.agentId == null ? _address(e) : '${_address(e)}/${e.agentId}';

  static RelayEntry? _relayOf(Vault vault, KnownHostEntry e) =>
      e.agentId == null ? null : vault.relays.where((relay) => relay.agentId == e.agentId).firstOrNull;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: Listenable.merge([_vault, _shownVaults]),
      builder: (context, _) {
        final all = _all;
        final removable = {
          for (final key in all)
            if (_mayRemove(key)) _idOf(key),
        };
        forgetMissing(removable.contains);
        return endsSelectionFirst(
          Scaffold(
            appBar: selecting
                ? selectionAppBar([
                    SelectionAction(
                      'deleteSelected',
                      Icons.delete_outline_rounded,
                      t.forgetKnownHosts,
                      deleteSelected,
                      danger: true,
                    ),
                  ])
                : AppBar(title: Text(t.knownHostsTitle)),
            body: withVaultSwitcher(
              _vault,
              ListView(
                padding: listPadding(context),
                children: [
                  Text(t.knownHostsIntro, style: TextStyle(color: c.muted, height: 1.45)),
                  const SizedBox(height: 14),
                  if (all.length > 5 || _query.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TextField(
                        key: const ValueKey('knownHostsSearch'),
                        textAlignVertical: TextAlignVertical.center,
                        onChanged: (v) => setState(() => _query = v),
                        decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: t.searchServers),
                      ),
                    ),
                  if (all.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Text(
                        t.noKnownHosts,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: c.muted),
                      ),
                    ),
                  ItemGrid(minWidth: 420, children: [for (final key in _shown) _card(t, key)]),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _card(AppLocalizations t, _TrustedKey key) {
    final c = context.colors;
    final (:vault, :entry, keptIn: _, record: _) = key;
    final id = _idOf(key), name = _name(entry), removable = _mayRemove(key), addable = _mayAddAsHost(key);
    return ItemCard(
      key: ValueKey('knownHost-$name'),
      icon: Icons.verified_user_outlined,
      selected: selected.contains(id),
      onTap: removable && (selecting || selectsWithKeyboard) ? () => tapSelects(id) : null,
      onLongPress: removable ? () => toggleSelected(id) : null,
      title: _address(entry),
      latinTitle: true,
      subtitle: withVaultBadge(
        vault,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (entry.agentId != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(switch (_relayOf(vault, entry)) {
                  final relay? => t.knownThroughRelay(relay.name),
                  null => t.knownThroughRemovedRelay,
                }),
              ),
            Text(
              '${entry.keyType}\n${entry.fingerprint}',
              textDirection: TextDirection.ltr,
              textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
              style: const TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 11.5,
                height: 1.4,
                fontFeatures: everyCharacterApart,
              ),
            ),
            if (_isOnlyMine(key)) Padding(padding: const EdgeInsets.only(top: 2), child: Text(t.sharedKeyTrustedByYou)),
          ],
        ),
      ),
      trailing: !addable && !removable
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (addable)
                  IconButton(
                    key: ValueKey('addAsHost-$name'),
                    tooltip: t.addAsHost,
                    iconSize: 19,
                    color: c.muted,
                    icon: const Icon(Icons.add_to_queue_rounded),
                    onPressed: () => _addAsHost(vault, entry),
                  ),
                if (removable)
                  IconButton(
                    key: ValueKey('forget-$name'),
                    tooltip: t.forgetKnownHost,
                    iconSize: 19,
                    color: c.muted,
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _remove([key]),
                  ),
              ],
            ),
    );
  }
}
