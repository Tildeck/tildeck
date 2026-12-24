import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../settings/device_settings.dart';
import '../ssh/local_files.dart';
import '../terminal/session_logs.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'file_texts.dart';
import 'history_page.dart' show durationText;
import 'item_card.dart';
import 'log_view_page.dart';
import 'search_box.dart';

Future<void> openLogs(
  BuildContext context, {
  required SessionLogs logs,
  required Vault vault,
  required DeviceSettingsStore settings,
  HostEntry? host,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => LogsPage(logs: logs, vault: vault, settings: settings, host: host),
  ),
);

Future<int?> deleteLogs(BuildContext context, SessionLogs logs, List<SavedLog> chosen) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t.deleteLogsTitle(chosen.length)),
      content: Text(t.deleteLogsBody),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmDeleteLogs'),
          autofocus: true,
          style: FilledButton.styleFrom(backgroundColor: context.colors.danger),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.deleteAction),
        ),
      ],
    ),
  );
  if (sure != true) return null;
  final left = await logs.delete(chosen);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(left == 0 ? t.logsDeleted(chosen.length) : t.logsNotDeleted(left))));
  return left;
}

class LogsPage extends StatefulWidget {
  const LogsPage({
    super.key,
    required this.logs,
    required this.vault,
    required this.settings,
    this.host,
    this.platform = const FilesPlatform(),
    this.files = const DeviceFiles(),
  });

  final SessionLogs logs;
  final Vault vault;
  final DeviceSettingsStore settings;
  final HostEntry? host;
  final FilesPlatform platform;
  final LocalFiles files;

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  late HostEntry? _host = widget.host;
  late var _owners = LogOwners(widget.vault);
  List<SavedLog>? _logs;
  var _unreadable = false;
  var _byHost = false;
  var _query = '';
  Set<String>? _chosen;

  Timer? _typing;
  StreamSubscription<(SavedLog, String)>? _search;
  final _lines = <String, String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _search?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    List<SavedLog>? found;
    try {
      found = await widget.logs.saved();
    } catch (_) {
      found = null;
    }
    if (!mounted) return;
    setState(() {
      _owners = LogOwners(widget.vault);
      _logs = found;
      _unreadable = found == null;
      _chosen = null;
    });
  }

  void _find(String query) {
    _typing?.cancel();
    _search?.cancel();
    setState(() {
      _query = query;
      _lines.clear();
      _search = null;
    });
    if (query.trim().isEmpty) return;
    _typing = Timer(const Duration(milliseconds: 250), () {
      final search = widget.logs.containing(query, _ofHost).listen((found) {
        final (log, line) = found;
        setState(() => _lines[log.name] = line);
      });
      search.onDone(() => setState(() => _search = null));
      setState(() => _search = search);
    });
  }

  List<SavedLog> get _ofHost => [
    for (final log in _logs ?? const <SavedLog>[])
      if (_host == null || _owners.hostOf(log)?.id == _host!.id) log,
  ];

  List<SavedLog> get _shown => [
    for (final log in _ofHost)
      if (_lines.containsKey(log.name) || matchesWords(_query, [_titleOf(log), _owners.addressOf(log)])) log,
  ];

  String _titleOf(SavedLog log) => _owners.hostOf(log)?.name ?? _owners.addressOf(log);

  Future<void> _open(SavedLog log) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LogViewPage(
          logs: widget.logs,
          log: log,
          title: _titleOf(log),
          address: _owners.addressOf(log),
          find: _lines.containsKey(log.name) ? _query.trim() : null,
          platform: widget.platform,
          files: widget.files,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _delete(List<SavedLog> logs) async {
    if (await deleteLogs(context, widget.logs, logs) != null && mounted) await _load();
  }

  void _toggle(SavedLog log) => setState(() {
    final chosen = _chosen ??= {};
    if (!chosen.remove(log.name)) chosen.add(log.name);
  });

  Future<void> _openFolder() async {
    final dir = await (await widget.logs.folder()).create(recursive: true);
    await widget.platform.openLocal(dir.path);
  }

  Future<void> _turnOn() async {
    await widget.settings.update(widget.settings.value.copyWith(sessionLogs: true));
    if (mounted) setState(() {});
  }

  PreferredSizeWidget _bar(AppLocalizations t, List<SavedLog> shown) {
    final deletable = [
      for (final log in shown)
        if (!log.recording) log,
    ];
    if (_chosen case final chosen?) {
      return AppBar(
        leading: IconButton(
          key: const ValueKey('endChoosing'),
          tooltip: t.cancel,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => setState(() => _chosen = null),
        ),
        title: Text(t.selectedCount(chosen.length)),
        actions: [
          IconButton(
            key: const ValueKey('chooseAllLogs'),
            tooltip: t.selectAll,
            icon: const Icon(Icons.select_all_rounded),
            onPressed: () => setState(() => _chosen = {for (final log in deletable) log.name}),
          ),
          IconButton(
            key: const ValueKey('deleteChosenLogs'),
            tooltip: t.deleteAction,
            icon: const Icon(Icons.delete_outline),
            onPressed: chosen.isEmpty
                ? null
                : () => _delete([
                    for (final log in _logs!)
                      if (chosen.contains(log.name)) log,
                  ]),
          ),
          const SizedBox(width: 8),
        ],
      );
    }
    return AppBar(
      title: Text(t.logsTitle),
      actions: [
        PopupMenuButton<VoidCallback>(
          key: const ValueKey('logsMenu'),
          tooltip: t.moreActions,
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            if (widget.platform.hasLocalFiles)
              PopupMenuItem(key: const ValueKey('openLogsFolder'), value: _openFolder, child: Text(t.openLogsFolder)),
            PopupMenuItem(
              key: const ValueKey('chooseLogs'),
              enabled: deletable.isNotEmpty,
              value: () => setState(() => _chosen = {}),
              child: Text(t.selectSeveral),
            ),
            PopupMenuItem(
              key: const ValueKey('deleteShownLogs'),
              enabled: deletable.isNotEmpty,
              value: () => _delete(deletable),
              child: Text(t.deleteAllLogs),
            ),
          ],
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _empty(AppLocalizations t) {
    if (_unreadable) {
      return EmptyPage(
        text: t.logsUnreadable,
        action: OutlinedButton(onPressed: _load, child: Text(t.tryAgain)),
      );
    }
    final host = _host;
    final none = host == null ? t.logsEmpty : t.logsEmptyOfHost(host.name);
    if (widget.settings.value.sessionLogs) return EmptyPage(text: '$none ${t.logsEmptyOn}');
    return EmptyPage(
      text: '$none ${t.logsEmptyOff}',
      action: FilledButton(key: const ValueKey('turnLogsOn'), onPressed: _turnOn, child: Text(t.sessionLogsLabel)),
    );
  }

  Widget _controls(AppLocalizations t, List<SavedLog> shown) {
    final c = context.colors;
    final locale = localeOf(context);
    final size = shown.fold(0, (sum, log) => sum + log.size);
    final deletable = [
      for (final log in _logs!)
        if (!log.recording) log,
    ];
    final host = _host;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.settings.value.sessionLogs && host == null) ...[
          Container(
            key: const ValueKey('logsOff'),
            padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 8, 6),
            decoration: BoxDecoration(
              color: c.raised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, color: c.muted, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(t.logsOffKept, style: const TextStyle(height: 1.4)),
                  ),
                ),
                if (deletable.isNotEmpty)
                  TextButton(
                    key: const ValueKey('deleteAllLogs'),
                    onPressed: () => _delete(deletable),
                    child: Text(t.deleteAllLogs),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isDesktopLayout(context) ? 340 : double.infinity),
              child: SearchBox(fieldKey: const ValueKey('searchLogs'), hint: t.searchLogs, onChanged: _find),
            ),
            SegmentedButton<bool>(
              key: const ValueKey('logsOrder'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: false, label: Text(t.logsByDate)),
                ButtonSegment(value: true, label: Text(t.logsByHost)),
              ],
              selected: {_byHost},
              onSelectionChanged: (choice) => setState(() => _byHost = choice.single),
            ),
            if (host != null)
              InputChip(
                key: const ValueKey('logsOfHost'),
                label: Text(host.name),
                onDeleted: () {
                  setState(() => _host = null);
                  _find(_query);
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          _search != null ? t.logsSearchingText : t.logsCount(shown.length, ltr(formatSize(size, locale))),
          key: const ValueKey('logsCount'),
          style: TextStyle(color: c.muted, fontSize: 12.5),
        ),
        if (shown.isEmpty && _search == null)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              t.noMatches,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.muted),
            ),
          ),
      ],
    );
  }

  List<Object> _rows(List<SavedLog> shown) {
    final locale = localeOf(context);
    final day = DateFormat.yMMMEd(locale);
    final groups = <String, List<SavedLog>>{};
    for (final log in shown) {
      (groups[_byHost ? _titleOf(log) : day.format(log.startedAt)] ??= []).add(log);
    }
    final names = groups.keys.toList();
    if (_byHost) names.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [
      for (final name in names) ...[name, ...groups[name]!],
    ];
  }

  Widget _heading(String name) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(4, 14, 4, 8),
    child: Text(
      name,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: context.colors.muted, fontWeight: FontWeight.w700),
    ),
  );

  Widget _card(AppLocalizations t, SavedLog log) {
    final c = context.colors;
    final locale = localeOf(context);
    final chosen = _chosen;
    final host = _owners.hostOf(log);
    final address = _owners.addressOf(log);
    final line = _lines[log.name];
    final started = _byHost ? formatDate(log.startedAt, locale) : DateFormat.Hm(locale).format(log.startedAt);
    final details = [
      started,
      if (!log.recording) durationText(t, log.writtenAt.difference(log.startedAt)),
      ltr(formatSize(log.size, locale)),
    ].join('  ·  ');
    final card = ItemCard(
      tapKey: ValueKey('log-${log.name}'),
      icon: Icons.article_outlined,
      title: host?.name ?? address,
      latinTitle: host == null,
      onTap: chosen == null
          ? () => _open(log)
          : log.recording
          ? null
          : () => _toggle(log),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (host != null && host.name != address)
            Text(
              address,
              textDirection: TextDirection.ltr,
              textAlign: startOf(context),
              overflow: TextOverflow.ellipsis,
            ),
          Text.rich(
            TextSpan(
              text: details,
              children: [
                if (log.recording)
                  TextSpan(
                    text: '  ·  ${t.logRecording}',
                    style: TextStyle(color: c.brand, fontWeight: FontWeight.w700),
                  ),
              ],
            ),
          ),
          if (line != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                line,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.ltr,
                textAlign: startOf(context),
                style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: c.ink),
              ),
            ),
        ],
      ),
      trailing: chosen != null
          ? Checkbox(
              key: ValueKey('chooseLog-${log.name}'),
              value: chosen.contains(log.name),
              onChanged: log.recording ? null : (_) => _toggle(log),
            )
          : PopupMenuButton<VoidCallback>(
              key: ValueKey('logMenu-${log.name}'),
              tooltip: t.moreActions,
              iconColor: c.muted,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(value: () => _open(log), child: Text(t.open)),
                logExportItem(context, log, platform: widget.platform, files: widget.files),
                PopupMenuItem(
                  key: const ValueKey('deleteLog'),
                  enabled: !log.recording,
                  value: () => _delete([log]),
                  child: Text(t.deleteAction),
                ),
              ],
            ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: chosen != null || log.recording ? card : GestureDetector(onLongPress: () => _toggle(log), child: card),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final logs = _logs;
    if (logs == null && !_unreadable) {
      return Scaffold(
        appBar: _bar(t, const []),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final shown = _shown;
    final empty = _unreadable || _ofHost.isEmpty;
    final rows = _rows(shown);
    return PopScope(
      canPop: _chosen == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => _chosen = null);
      },
      child: Scaffold(
        appBar: _bar(t, shown),
        body: empty
            ? _empty(t)
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: ListView.builder(
                    padding: listPadding(context),
                    itemCount: rows.length + 1,
                    itemBuilder: (_, i) => i == 0
                        ? _controls(t, shown)
                        : switch (rows[i - 1]) {
                            final SavedLog log => _card(t, log),
                            final name => _heading('$name'),
                          },
                  ),
                ),
              ),
      ),
    );
  }
}

PopupMenuItem<VoidCallback> logExportItem(
  BuildContext context,
  SavedLog log, {
  required FilesPlatform platform,
  required LocalFiles files,
}) {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) => messenger.showSnackBar(SnackBar(content: Text(text)));

  Future<void> show() async {
    if (!await platform.showLocal(log.file.path)) say(t.logGone);
  }

  Future<void> save() async {
    try {
      final copy = await files.downloadTarget(log.name);
      await log.file.copy(copy.path);
      final kept = await files.keep(copy, log.name);
      if (kept != null) say(t.logCopySaved(ltr(kept)));
    } on FileSystemException {
      say(t.logCopyFailed);
    }
  }

  return platform.hasLocalFiles
      ? PopupMenuItem(key: const ValueKey('showLog'), value: show, child: Text(t.showInFolder))
      : PopupMenuItem(key: const ValueKey('saveLogCopy'), value: save, child: Text(t.saveLogCopy));
}
