import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart';
import 'item_card.dart';

/// The servers whose keys this vault trusts, with their fingerprints.
/// Removing one makes the next connection ask again, as for a new server.
class KnownHostsPage extends StatefulWidget {
  const KnownHostsPage({super.key, required this.vault});

  final Vault vault;

  @override
  State<KnownHostsPage> createState() => _KnownHostsPageState();
}

class _KnownHostsPageState extends State<KnownHostsPage> {
  String _query = '';

  Future<void> _remove(KnownHostEntry entry) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await widget.vault.delete(entry.id);
    messenger.showSnackBar(
      SnackBar(
        content: Text(t.knownHostRemoved),
        action: SnackBarAction(label: t.undo, onPressed: () => widget.vault.put(entry)),
      ),
    );
  }

  bool _isSaved(KnownHostEntry entry) => widget.vault.hosts.any(
    (h) =>
        h.isSsh &&
        h.host.toLowerCase() == entry.host.toLowerCase() &&
        withInheritedAddress(widget.vault, h).port == entry.port,
  );

  Future<void> _addAsHost(KnownHostEntry entry) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HostEditorPage(
        vault: widget.vault,
        template: HostEntry(
          id: widget.vault.newId(),
          name: entry.host,
          host: entry.host,
          port: entry.port,
          ownPort: entry.port != 22,
          username: '',
        ),
      ),
    ),
  );

  static String _address(KnownHostEntry e) => e.port == 22 ? e.host : '${e.host}:${e.port}';

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final ltrStart = Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left;
    return Scaffold(
      appBar: AppBar(title: Text(t.knownHostsTitle)),
      body: ListenableBuilder(
        listenable: widget.vault,
        builder: (context, _) {
          final all = widget.vault.knownHosts..sort((a, b) => _address(a).compareTo(_address(b)));
          final query = _query.trim().toLowerCase();
          final shown = query.isEmpty ? all : all.where((e) => _address(e).toLowerCase().contains(query)).toList();
          return ListView(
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
                  for (final e in shown)
                    ItemCard(
                      key: ValueKey('knownHost-${_address(e)}'),
                      icon: Icons.verified_user_outlined,
                      title: _address(e),
                      latinTitle: true,
                      // The whole fingerprint: it is what is compared.
                      subtitle: Text(
                        '${e.keyType}\n${e.fingerprint}',
                        textDirection: TextDirection.ltr,
                        textAlign: ltrStart,
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.4),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!_isSaved(e))
                            IconButton(
                              key: ValueKey('addAsHost-${_address(e)}'),
                              tooltip: t.addAsHost,
                              iconSize: 19,
                              color: c.muted,
                              icon: const Icon(Icons.add_to_queue_rounded),
                              onPressed: () => _addAsHost(e),
                            ),
                          IconButton(
                            key: ValueKey('forget-${_address(e)}'),
                            tooltip: t.forgetKnownHost,
                            iconSize: 19,
                            color: c.muted,
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _remove(e),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
