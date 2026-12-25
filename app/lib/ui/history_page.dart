import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../l10n/app_localizations.dart';
import '../settings/device_settings.dart';
import '../ssh/quick_target.dart';
import '../ssh/ssh_connector.dart' show ConnectionProtocol;
import '../terminal/session_logs.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'host_editor_page.dart' show showNewHostEditor;
import 'log_tabs.dart';
import 'log_view_page.dart';
import 'logs_page.dart';
import 'quick_connect.dart' show quickHost;
import 'search_box.dart';
import 'undo.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.vault,
    required this.onReconnect,
    this.onFiles,
    this.logs,
    this.settings,
  });

  final Vault vault;
  final void Function(HostEntry host) onReconnect;
  final void Function(HostEntry host)? onFiles;
  final SessionLogs? logs;
  final DeviceSettingsStore? settings;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  Vault get vault => widget.vault;

  var _query = '';
  var _saved = const <SavedLog>[];
  Object? _newest;

  @override
  void initState() {
    super.initState();
    vault.addListener(_onVault);
    _onVault();
  }

  @override
  void dispose() {
    vault.removeListener(_onVault);
    super.dispose();
  }

  void _onVault() {
    final newest = vault.history.firstOrNull;
    final state = (newest?.id, newest?.endedAt);
    if (state == _newest) return;
    _newest = state;
    _readLogs();
  }

  Future<void> _readLogs() async {
    try {
      final saved = await widget.logs?.saved();
      if (saved != null && mounted) setState(() => _saved = saved);
    } catch (_) {
      return;
    }
  }

  Future<void> _openLogs() async {
    await openLogs(context, logs: widget.logs!, vault: vault, settings: widget.settings!);
    await _readLogs();
  }

  Future<void> _openLog(SavedLog log, LogOwners owners) async {
    final address = owners.addressOf(log);
    final title = owners.hostOf(log)?.name ?? address;
    await openLogPage(
      context,
      title: AppLocalizations.of(context).logOf(title),
      page: (leave) => LogViewPage(logs: widget.logs!, log: log, title: title, address: address, onDeleted: leave),
    );
    await _readLogs();
  }

  Future<void> _clear(BuildContext context) async {
    final show = undoOf(context);
    final said = AppLocalizations.of(context).historyCleared;
    show(said, await changeForNow(vault, deleting: vault.history));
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
          if (widget.logs != null)
            MediaQuery.sizeOf(context).width < 480
                ? IconButton(
                    key: const ValueKey('openLogs'),
                    tooltip: t.logsTitle,
                    icon: const Icon(Icons.article_outlined),
                    onPressed: _openLogs,
                  )
                : TextButton.icon(
                    key: const ValueKey('openLogs'),
                    icon: const Icon(Icons.article_outlined, size: 18),
                    label: Text(t.logsTitle),
                    onPressed: _openLogs,
                  ),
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
          final owners = LogOwners(vault);
          final shown = [
            for (final (i, entry) in history.indexed)
              if (matchesWords(_query, [?vault.entry<HostEntry>(entry.hostId)?.name, entry.label, ?entry.device]))
                (i, entry),
          ];
          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: shown.isEmpty ? 2 : shown.length + 1,
            separatorBuilder: (_, i) => i == 0 ? const SizedBox(height: 8) : Divider(height: 1, color: c.line),
            itemBuilder: (context, row) {
              if (row == 0) {
                return Padding(
                  padding: EdgeInsets.symmetric(horizontal: isDesktopLayout(context) ? 28 : 16),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: isDesktopLayout(context) ? 340 : double.infinity),
                      child: SearchBox(
                        fieldKey: const ValueKey('searchHistory'),
                        hint: t.searchHistory,
                        onChanged: (query) => setState(() => _query = query),
                      ),
                    ),
                  ),
                );
              }
              if (shown.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    t.noMatches,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.muted),
                  ),
                );
              }
              final (i, entry) = shown[row - 1];
              final log = owners.logOf(entry, _saved);
              final saved = vault.entry<HostEntry>(entry.hostId);
              final address = saved == null ? _addressOf(entry) : null;
              final host = saved ?? (address == null ? null : quickHost(vault, address));
              final unsaved = host != null && vault.entry<HostEntry>(host.id) == null;
              final start = Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left;
              final when = DateFormat.yMMMd(locale).add_Hm().format(entry.startedAt.toLocal());
              final details = [
                when,
                if (entry.files) t.filesTitle,
                if (entry.endedAt != null) durationText(t, entry.endedAt!.difference(entry.startedAt)),
                if (entry.device != null) entry.device!,
              ].join('  ·  ');
              return ListTile(
                key: ValueKey('history-$i'),
                leading: Icon(
                  entry.failed
                      ? Icons.error_outline_rounded
                      : entry.files
                      ? Icons.folder_open_rounded
                      : Icons.history_rounded,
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
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (log != null)
                      IconButton(
                        key: ValueKey('historyLog-$i'),
                        tooltip: t.openLog,
                        color: c.brand,
                        icon: const Icon(Icons.article_outlined),
                        onPressed: () => _openLog(log, owners),
                      ),
                    if (unsaved)
                      IconButton(
                        key: ValueKey('saveHistory-$i'),
                        tooltip: t.saveAsHost,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        onPressed: () => showNewHostEditor(context, vault, template: host),
                      )
                    else if (host != null)
                      SizedBox(width: 48, child: Icon(Icons.replay_rounded, color: c.muted)),
                  ],
                ),
                onTap: host == null
                    ? null
                    : () {
                        Navigator.maybePop(context);
                        (entry.files ? widget.onFiles ?? widget.onReconnect : widget.onReconnect)(host);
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
