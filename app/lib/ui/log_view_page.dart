import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';

import '../activity.dart';
import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../ssh/local_files.dart';
import '../terminal/log_note.dart';
import '../terminal/session_logs.dart';
import '../theme.dart';
import 'action_menu.dart';
import 'file_editor_page.dart' show EditorFindBar, isDesktop;
import 'file_texts.dart';
import 'item_card.dart' show EmptyPage;
import 'log_notes.dart';
import 'logs_page.dart' show deleteLogs, logCopyItem, logSyncedPart;
import 'while_unlocked.dart';

class LogViewPage extends StatelessWidget {
  const LogViewPage({
    super.key,
    required this.logs,
    required this.log,
    required this.title,
    required this.address,
    this.find,
    this.onDeleted,
    this.platform = const FilesPlatform(),
    this.files = const DeviceFiles(),
  });

  final SessionLogs logs;
  final SavedLog log;
  final String title;
  final String address;
  final String? find;
  final VoidCallback? onDeleted;
  final FilesPlatform platform;
  final LocalFiles files;

  @override
  Widget build(BuildContext context) => WhileUnlocked(vault: logs.vault, child: _OpenLogView(this));
}

class _OpenLogView extends StatefulWidget {
  const _OpenLogView(this.page);

  final LogViewPage page;

  @override
  State<_OpenLogView> createState() => _OpenLogViewState();
}

class _OpenLogViewState extends State<_OpenLogView> {
  CodeLineEditingController? _text;
  CodeFindController? _find;
  late LogNote _note = widget.page.log.note;
  var _cut = false;
  var _onlySynced = false;
  var _damaged = false;
  var _gone = false;

  final _toolbar = MobileSelectionToolbarController(
    builder: ({required context, required anchors, required controller, required onDismiss, required onRefresh}) =>
        AdaptiveTextSelectionToolbar.buttonItems(
          anchors: anchors,
          buttonItems: [
            if (!controller.selection.isCollapsed)
              ContextMenuButtonItem(
                type: ContextMenuButtonType.copy,
                onPressed: () {
                  controller.copy();
                  onDismiss();
                },
              ),
            if (!controller.isAllSelected)
              ContextMenuButtonItem(
                type: ContextMenuButtonType.selectAll,
                onPressed: () {
                  controller.selectAll();
                  onRefresh();
                },
              ),
          ],
        ),
  );

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final (:text, :cut, :onlySynced, :damaged) = await widget.page.logs.read(widget.page.log);
      final note = await widget.page.logs.noteOf(widget.page.log).onError<Object>((_, _) => widget.page.log.note);
      if (!mounted) return;
      final controller = CodeLineEditingController.fromText(text)..addListener(userActivity.ping);
      final find = CodeFindController(controller);
      if (widget.page.find case final wanted?) {
        find.findInputController.text = wanted;
        find.findMode();
      }
      setState(() {
        _text = controller;
        _find = find;
        _note = note;
        _cut = cut;
        _onlySynced = onlySynced;
        _damaged = damaged;
      });
    } catch (_) {
      if (mounted) setState(() => _gone = true);
    }
  }

  @override
  void dispose() {
    _find?.dispose();
    _text?.dispose();
    super.dispose();
  }

  static const _mostInPhoneClipboard = 250000;

  Future<void> _copy() async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (!widget.page.platform.hasLocalFiles && _text!.text.length > _mostInPhoneClipboard) {
      messenger.showSnackBar(SnackBar(content: Text(t.logTooLongToCopy)));
      return;
    }
    await Clipboard.setData(ClipboardData(text: _text!.text));
    messenger.showSnackBar(SnackBar(content: Text(t.copied)));
  }

  Future<void> _delete() async {
    if (await deleteLogs(context, widget.page.logs, [widget.page.log]) != 0 || !mounted) return;
    widget.page.onDeleted == null ? Navigator.pop(context) : widget.page.onDeleted!();
  }

  Future<void> _change(Future<LogNote?> Function() change) async {
    final note = await change();
    if (note != null && mounted) setState(() => _note = note);
  }

  Widget _reader(CodeLineEditingController text, CodeFindController find) {
    final c = context.colors;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: CodeEditor(
        key: const ValueKey('logText'),
        controller: text,
        findController: find,
        toolbarController: _toolbar,
        readOnly: true,
        showCursorWhenReadOnly: false,
        autofocus: isDesktop(context) && widget.page.find == null,
        wordWrap: true,
        chunkAnalyzer: const NonCodeChunkAnalyzer(),
        padding: const EdgeInsets.fromLTRB(12, 10, 16, 10),
        style: CodeEditorStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: 13,
          fontHeight: 1.45,
          textColor: c.ink,
          backgroundColor: c.surface,
          selectionColor: c.brand.withValues(alpha: 0.28),
          highlightColor: c.brandBright.withValues(alpha: 0.35),
        ),
        findBuilder: (context, controller, _) => EditorFindBar(controller: controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = _text, find = _find;
    final locale = localeOf(context);
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.page.title,
              textDirection: widget.page.title == widget.page.address ? TextDirection.ltr : null,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            Text(
              [
                formatDate(widget.page.log.startedAt, locale),
                if (widget.page.log.otherDevice case final device?) t.logFromDevice(joinedNames([device])),
                if (widget.page.title != widget.page.address) ltr(widget.page.address),
              ].join('  ·  '),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ],
        ),
        actions: [
          if (text != null && find != null) ...[
            IconButton(
              key: const ValueKey('findInLog'),
              tooltip: t.findInFile,
              icon: const Icon(Icons.search_rounded),
              onPressed: () => find.value == null ? find.findMode() : find.close(),
            ),
            IconButton(
              key: const ValueKey('copyLog'),
              tooltip: t.copyWholeLog,
              icon: const Icon(Icons.copy_rounded, size: 20),
              onPressed: _copy,
            ),
          ],
          ActionMenuButton<VoidCallback>(
            key: const ValueKey('logViewMenu'),
            tooltip: t.moreActions,
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              ...logNoteItems(
                context,
                _note,
                onBookmark: () =>
                    _change(() => setLogBookmark(context, widget.page.logs, widget.page.log, on: !_note.bookmarked)),
                onComment: () => _change(() => editLogComment(context, widget.page.logs, widget.page.log)),
              ),
              logCopyItem(context, widget.page.logs, widget.page.log, files: widget.page.files),
              PopupMenuItem(
                key: const ValueKey('deleteLog'),
                enabled: !widget.page.log.recording,
                value: _delete,
                child: MenuLabel.delete(t.deleteAction),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: _gone
            ? EmptyPage(text: t.logGone)
            : text == null || find == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_note != noLogNote)
                    Container(
                      key: const ValueKey('logNote'),
                      color: c.brand.withValues(alpha: 0.1),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: LogNoteText(note: _note),
                    ),
                  for (final (key, text) in [
                    if (_cut)
                      _onlySynced
                          ? ('logSyncedPart', logSyncedPart(t, locale))
                          : ('logCut', t.logCut(ltr(formatSize(SessionLogs.shownAtMost, locale)))),
                    if (_damaged) ('logDamaged', t.logDamaged),
                  ])
                    Container(
                      key: ValueKey(key),
                      color: c.brand.withValues(alpha: 0.1),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Text(text),
                    ),
                  Expanded(child: _reader(text, find)),
                ],
              ),
      ),
    );
  }
}
