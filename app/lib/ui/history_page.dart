import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../l10n/app_localizations.dart';
import '../ssh/quick_target.dart';
import '../ssh/ssh_connector.dart' show ConnectionProtocol;
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart' show showNewHostEditor;
import 'quick_connect.dart' show quickHost;
import 'undo.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key, required this.vault, required this.onReconnect});

  final Vault vault;
  final void Function(HostEntry host) onReconnect;

  Future<void> _clear(BuildContext context) async {
    final show = undoOf(context);
    final said = AppLocalizations.of(context).historyCleared;
    final before = vault.history;
    await vault.putAll(const [], deleting: [for (final entry in before) entry.id]);
    show(said, () => vault.putAll(before));
  }

  static QuickTarget? _addressOf(ConnectionLogEntry entry) => switch (entry.protocol) {
    ConnectionProtocol.serial || ConnectionProtocol.local => null,
    ConnectionProtocol.telnet => QuickTarget.parse('telnet://${entry.label}'),
    ConnectionProtocol.ssh => QuickTarget.parse('ssh://${entry.label}') ?? QuickTarget.parse(entry.label),
    null => QuickTarget.parse(entry.label),
  };

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = Localizations.localeOf(context).toLanguageTag();
    return Scaffold(
      appBar: AppBar(
        title: Text(t.historyTitle),
        actions: [
          ListenableBuilder(
            listenable: vault,
            builder: (context, _) => TextButton(
              key: const ValueKey('clearHistory'),
              onPressed: vault.history.isEmpty ? null : () => _clear(context),
              child: Text(t.clearHistory),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListenableBuilder(
        listenable: vault,
        builder: (context, _) {
          final history = vault.history;
          if (history.isEmpty) {
            return Center(
              child: Text(t.historyEmpty, style: TextStyle(color: c.muted)),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: history.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: c.line),
            itemBuilder: (context, i) {
              final entry = history[i];
              final saved = vault.entry<HostEntry>(entry.hostId);
              final address = saved == null ? _addressOf(entry) : null;
              final host = saved ?? (address == null ? null : quickHost(vault, address));
              final unsaved = host != null && vault.entry<HostEntry>(host.id) == null;
              final start = Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left;
              final when = DateFormat.yMMMd(locale).add_Hm().format(entry.startedAt.toLocal());
              final details = [
                when,
                if (entry.endedAt != null) durationText(t, entry.endedAt!.difference(entry.startedAt)),
                if (entry.device != null) entry.device!,
              ].join('  ·  ');
              return ListTile(
                key: ValueKey('history-$i'),
                leading: Icon(
                  entry.failed ? Icons.error_outline_rounded : Icons.history_rounded,
                  color: entry.failed ? c.danger : c.brand,
                ),
                title: Text(
                  saved?.name ?? entry.label,
                  textDirection: saved == null ? TextDirection.ltr : null,
                  textAlign: saved == null ? start : null,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (saved != null) Text(entry.label, textDirection: TextDirection.ltr, textAlign: start),
                    Text(details, style: TextStyle(color: c.muted, fontSize: 12)),
                  ],
                ),
                trailing: host == null
                    ? null
                    : unsaved
                    ? IconButton(
                        key: ValueKey('saveHistory-$i'),
                        tooltip: t.saveAsHost,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        onPressed: () => showNewHostEditor(context, vault, template: host),
                      )
                    : Icon(Icons.replay_rounded, color: c.muted),
                onTap: host == null
                    ? null
                    : () {
                        Navigator.maybePop(context);
                        onReconnect(host);
                      },
              );
            },
          );
        },
      ),
    );
  }
}

String durationText(AppLocalizations t, Duration d) {
  if (d.inHours > 0) return t.durationHours(d.inHours, d.inMinutes % 60);
  if (d.inMinutes > 0) return t.durationMinutes(d.inMinutes);
  return t.durationSeconds(d.inSeconds);
}
