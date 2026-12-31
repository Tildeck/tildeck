import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../repeated.dart';
import '../settings/device_settings.dart';
import '../ssh/local_files.dart';
import '../terminal/log_note.dart';
import '../terminal/session_logs.dart';
import '../terminal/synced_logs.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'file_texts.dart';
import 'grouped_list.dart';
import 'history_page.dart' show durationText;
import 'item_card.dart';
import 'item_selection.dart';
import 'log_notes.dart';
import 'log_tabs.dart';
import 'log_view_page.dart';
import 'search_box.dart';
import 'while_unlocked.dart';
import 'vault_switcher.dart';

Future<void> openLogs(
  BuildContext context, {
  required SessionLogs logs,
  required PersonalVault vault,
  required DeviceSettingsStore settings,
  HostPlace? host,
}) => openLogPage(
  context,
  title: host == null ? AppLocalizations.of(context).logsTitle : AppLocalizations.of(context).logOf(host.host.name),
  page: (_) => LogsPage(logs: logs, vault: vault, settings: settings, host: host),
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

class LogsPage extends StatelessWidget {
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
  final PersonalVault vault;
  final DeviceSettingsStore settings;
  final HostPlace? host;
  final FilesPlatform platform;
  final LocalFiles files;

  @override
  Widget build(BuildContext context) => WhileUnlocked(vault: vault, child: _OpenLogsPage(this));
}

class _OpenLogsPage extends StatefulWidget {
  const _OpenLogsPage(this.page);

  final LogsPage page;

  @override
  State<_OpenLogsPage> createState() => _OpenLogsPageState();
}

class _OpenLogsPageState extends State<_OpenLogsPage> with ItemSelection {
  SessionLogs get _logSource => widget.page.logs;

  late HostPlace? _host = widget.page.host;

  bool _isOfHost(SavedLog log) => switch (_host) {
    final place? => _owners.refOf(log) == place.vault.refTo(place.host.id),
    null => true,
  };

  late var _owners = LogOwners(widget.page.vault);
  List<SavedLog>? _logs;
  var _unreadable = false;
  var _byHost = false;
  var _bookmarked = false;
  var _query = '';

  Timer? _typing;
  StreamSubscription<(SavedLog, String)>? _search;
  final _lines = <String, String>{};

  late final _loading = Repeated(_readLogs);

  @override
  void initState() {
    super.initState();
    _logSource.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _logSource.removeListener(_load);
    _typing?.cancel();
    _search?.cancel();
    super.dispose();
  }

  Future<void> _load() => _loading.run();

  Future<void> _readLogs() async {
    if (!mounted) return;
    List<SavedLog>? found;
    try {
      found = await _logSource.saved();
    } catch (_) {
      found = null;
    }
    if (!mounted) return;
    setState(() {
      _owners = LogOwners(widget.page.vault);
      _logs = found;
      _unreadable = found == null;
      selected = selected.intersection({for (final log in found ?? const <SavedLog>[]) log.id});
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
      final search = _logSource.containing(query, _ofHost).listen((found) {
        final (log, line) = found;
        setState(() => _lines[log.id] = line);
      });
      search.onDone(() => setState(() => _search = null));
      setState(() => _search = search);
    });
  }

  List<SavedLog> get _ofHost => [
    for (final log in _logs ?? const <SavedLog>[])
      if (_isOfHost(log) && (!_bookmarked || log.note.bookmarked)) log,
  ];

  List<SavedLog> get _shown => [
    for (final log in _ofHost)
      if (_lines.containsKey(log.id) || matchesWords(_query, [_titleOf(log), log.address, log.note.comment])) log,
  ];

  String _titleOf(SavedLog log) =>
      _owners.hostOf(log)?.host.name ?? (log.readable ? log.address : AppLocalizations.of(context).logUnreadable);

  Future<void> _open(SavedLog log) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LogViewPage(
          logs: _logSource,
          log: log,
          title: _titleOf(log),
          address: log.address,
          find: _lines.containsKey(log.id) ? _query.trim() : null,
          platform: widget.page.platform,
          files: widget.page.files,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _delete(List<SavedLog> logs) async {
    if (await deleteLogs(context, _logSource, logs) != null && mounted) await _load();
  }

  Future<void> _note(Future<LogNote?> Function() change) async {
    if (await change() != null && mounted) await _load();
  }

  @override
  List<String> get shownIds => [
    for (final log in _shown)
      if (!log.recording) log.id,
  ];

  @override
  void deleteSelected() => _delete([
    for (final log in _logs!)
      if (selected.contains(log.id)) log,
  ]);

  Future<void> _turnOn() async {
    await widget.page.settings.update(widget.page.settings.value.copyWith(sessionLogs: true));
    if (mounted) setState(() {});
  }

  PreferredSizeWidget _bar(AppLocalizations t, List<SavedLog> shown) {
    final deletable = [
      for (final log in shown)
        if (!log.recording) log,
    ];
    if (selecting) {
      return selectionAppBar([
        SelectionAction('deleteSelected', Icons.delete_outline_rounded, t.deleteAction, deleteSelected, danger: true),
      ]);
    }
    return AppBar(
      title: Text(t.logsTitle),
      actions: [
        ActionMenuButton<VoidCallback>(
          key: const ValueKey('logsMenu'),
          tooltip: t.moreActions,
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(
              key: const ValueKey('deleteShownLogs'),
              enabled: deletable.isNotEmpty,
              value: () => _delete(deletable),
              child: MenuLabel.delete(t.deleteAllLogs),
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
    final none = host == null ? t.logsEmpty : t.logsEmptyOfHost(host.host.name);
    if (widget.page.settings.value.sessionLogs) return EmptyPage(text: '$none ${t.logsEmptyOn}');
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
        if (!widget.page.settings.value.sessionLogs && host == null) ...[
          Container(
            key: const ValueKey('logsOff'),
            padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 8, 6),
            decoration: BoxDecoration(
              color: c.raised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.cardLine),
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
            if (_bookmarked || _logs!.any((log) => log.note.bookmarked))
              FilterChip(
                key: const ValueKey('bookmarkedLogs'),
                label: Text(t.logsBookmarkedOnly),
                selected: _bookmarked,
                onSelected: (on) {
                  setState(() => _bookmarked = on);
                  _find(_query);
                },
              ),
            if (host != null)
              InputChip(
                key: const ValueKey('logsOfHost'),
                label: Text(host.host.name),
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
    final host = _owners.hostOf(log);
    final address = log.address;
    final line = _lines[log.id];
    final started = _byHost ? formatDate(log.startedAt, locale) : DateFormat.Hm(locale).format(log.startedAt);
    final details = [
      started,
      if (log.otherDevice case final device?) t.logFromDevice(joinedNames([device])),
      if (log.readable && !log.recording) durationText(t, log.writtenAt.difference(log.startedAt)),
      ltr(formatSize(log.size, locale)),
    ].join('  ·  ');
    final card = ItemCard(
      tapKey: ValueKey('log-${log.id}'),
      icon: Icons.article_outlined,
      title: _titleOf(log),
      latinTitle: host == null && log.readable,
      selected: selected.contains(log.id),
      onTap: () {
        if (log.recording ? !selecting : !tapSelects(log.id)) _open(log);
      },
      onLongPress: log.recording ? null : () => toggleSelected(log.id),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?(host == null ? null : VaultBadge.of(host.vault)),
          if (host != null && host.host.name != address)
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
          if (log.note != noLogNote)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LogNoteText(note: log.note, mostLines: 2),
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
      trailing: selecting
          ? null
          : ActionMenuButton<VoidCallback>(
              key: ValueKey('logMenu-${log.id}'),
              tooltip: t.moreActions,
              iconColor: c.muted,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(value: () => _open(log), child: MenuLabel(Icons.open_in_new_rounded, t.open)),
                ...logNoteItems(
                  context,
                  log.note,
                  onBookmark: () => _note(() => setLogBookmark(context, _logSource, log, on: !log.note.bookmarked)),
                  onComment: () => _note(() => editLogComment(context, _logSource, log)),
                ),
                logCopyItem(context, _logSource, log, files: widget.page.files),
                PopupMenuItem(
                  key: const ValueKey('deleteLog'),
                  enabled: !log.recording,
                  value: () => _delete([log]),
                  child: MenuLabel.delete(t.deleteAction),
                ),
              ],
            ),
    );
    return card;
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
    final empty = _unreadable || (_ofHost.isEmpty && !_bookmarked);
    final rows = _rows(shown);
    return endsSelectionFirst(
      Scaffold(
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
                            final SavedLog log when context.shape.phone => GroupedRow(
                              first: rows[i - 2] is String,
                              last: i == rows.length || rows[i] is String,
                              child: _card(t, log),
                            ),
                            final SavedLog log => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _card(t, log),
                            ),
                            final name => _heading('$name'),
                          },
                  ),
                ),
              ),
      ),
    );
  }
}

String logSyncedPart(AppLocalizations t, String locale) =>
    t.logSyncedPart(ltr(formatSize(SyncedLogs.longestText, locale)));

PopupMenuItem<VoidCallback> logCopyItem(
  BuildContext context,
  SessionLogs logs,
  SavedLog log, {
  required LocalFiles files,
}) {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final localeName = localeOf(context);
  void say(String text) => messenger.showSnackBar(SnackBar(content: Text(text)));

  Future<void> save() async {
    try {
      var damaged = false;
      final kept = await files.save(log.fileName, logs.copyOf(log, onDamaged: () => damaged = true));
      if (kept == null) return;
      final said = damaged ? t.logCopyDamaged(ltr(kept)) : t.logCopySaved(ltr(kept));
      say(log.isOnlyTheEnd ? '$said\n${logSyncedPart(t, localeName)}' : said);
    } catch (_) {
      say(t.logCopyFailed);
    }
  }

  return PopupMenuItem(
    key: const ValueKey('saveLogCopy'),
    value: save,
    child: MenuLabel(Icons.save_alt_rounded, t.saveLogCopy),
  );
}
