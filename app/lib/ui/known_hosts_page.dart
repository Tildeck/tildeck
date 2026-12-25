import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart';
import 'item_card.dart';
import 'item_selection.dart';
import 'undo.dart';

/// The servers whose keys this vault trusts, with their fingerprints.
/// Removing one makes the next connection ask again, as for a new server.
class KnownHostsPage extends StatefulWidget {
  const KnownHostsPage({super.key, required this.vault});

  final Vault vault;

  @override
  State<KnownHostsPage> createState() => _KnownHostsPageState();
}

class _KnownHostsPageState extends State<KnownHostsPage> with ItemSelection {
  String _query = '';

  List<KnownHostEntry> get _shown {
    final query = _query.trim().toLowerCase();
    return [
      for (final entry in widget.vault.knownHosts)
        if (_address(entry).toLowerCase().contains(query)) entry,
    ]..sort((a, b) => _address(a).compareTo(_address(b)));
  }

  @override
  List<String> get shownIds => [for (final entry in _shown) entry.id];

  Future<void> _remove(List<KnownHostEntry> entries) async {
    if (entries.isEmpty) return;
    final show = undoOf(context);
    final message = AppLocalizations.of(context).knownHostsRemoved(entries.length);
    show(message, await changeForNow(widget.vault, deleting: entries));
    if (mounted) clearSelection();
  }

  @override
  void deleteSelected() => _remove([
    for (final entry in widget.vault.knownHosts)
      if (selected.contains(entry.id)) entry,
  ]);

  bool _isSaved(KnownHostEntry entry) => widget.vault.hosts.any(
    (h) =>
        h.isSsh &&
        h.host.toLowerCase() == entry.address.toLowerCase() &&
        withInheritedAddress(widget.vault, h).port == entry.port &&
        isReachedThrough(widget.vault, h, entry.agentId),
  );

  Future<void> _addAsHost(KnownHostEntry entry) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HostEditorPage(
        vault: widget.vault,
        template: HostEntry(
          id: widget.vault.newId(),
          name: entry.address,
          host: entry.address,
          port: entry.port,
          proxyId: _relayOf(entry)?.id,
          ownPort: entry.port != 22,
          username: '',
        ),
      ),
    ),
  );

  static String _address(KnownHostEntry e) => e.port == 22 ? e.address : '${e.address}:${e.port}';

  static String _name(KnownHostEntry e) => e.agentId == null ? _address(e) : '${_address(e)}/${e.agentId}';

  RelayEntry? _relayOf(KnownHostEntry e) =>
      e.agentId == null ? null : widget.vault.relays.where((relay) => relay.agentId == e.agentId).firstOrNull;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final ltrStart = Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left;
    return ListenableBuilder(
      listenable: widget.vault,
      builder: (context, _) {
        forgetMissing((id) => widget.vault.entry<KnownHostEntry>(id) != null);
        final all = widget.vault.knownHosts;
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
            body: ListView(
              padding: listPadding(context),
              children: [
                Text(t.knownHostsIntro, style: TextStyle(color: c.muted, height: 1.45)),
                const SizedBox(height: 14),
                if (all.length > 5)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: TextField(
                      key: const ValueKey('knownHostsSearch'),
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
                ItemGrid(
                  minWidth: 420,
                  children: [
                    for (final e in _shown)
                      ItemCard(
                        key: ValueKey('knownHost-${_name(e)}'),
                        icon: Icons.verified_user_outlined,
                        selected: selected.contains(e.id),
                        onTap: selecting || selectsWithKeyboard ? () => tapSelects(e.id) : null,
                        onLongPress: () => toggleSelected(e.id),
                        title: _address(e),
                        latinTitle: true,
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (e.agentId != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text(switch (_relayOf(e)) {
                                  final relay? => t.knownThroughRelay(relay.name),
                                  null => t.knownThroughRemovedRelay,
                                }),
                              ),
                            Text(
                              '${e.keyType}\n${e.fingerprint}',
                              textDirection: TextDirection.ltr,
                              textAlign: ltrStart,
                              style: const TextStyle(
                                fontFamily: 'JetBrainsMono',
                                fontSize: 11.5,
                                height: 1.4,
                                fontFeatures: everyCharacterApart,
                              ),
                            ),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!_isSaved(e) && (e.agentId == null || _relayOf(e) != null))
                              IconButton(
                                key: ValueKey('addAsHost-${_name(e)}'),
                                tooltip: t.addAsHost,
                                iconSize: 19,
                                color: c.muted,
                                icon: const Icon(Icons.add_to_queue_rounded),
                                onPressed: () => _addAsHost(e),
                              ),
                            IconButton(
                              key: ValueKey('forget-${_name(e)}'),
                              tooltip: t.forgetKnownHost,
                              iconSize: 19,
                              color: c.muted,
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => _remove([e]),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
