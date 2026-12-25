import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';

import '../activity.dart';
import '../files/code_language.dart';
import '../l10n/app_localizations.dart';
import '../ssh/file_browser.dart';
import '../theme.dart';
import 'file_dialogs.dart';
import 'file_texts.dart';

class FileEditorPage extends StatefulWidget {
  const FileEditorPage({super.key, required this.browser, required this.file, this.inStrip = false});

  final FileBrowser browser;
  final EditedFile file;
  final bool inStrip;

  @override
  State<FileEditorPage> createState() => FileEditorPageState();
}

class FileEditorPageState extends State<FileEditorPage> {
  late final text = CodeLineEditingController.fromText(widget.file.text);
  late final _find = CodeFindController(text);
  final _keyboard = FocusNode(debugLabel: 'fileEditor');
  late final _tabs = widget.file.text.contains('\n\t') || widget.file.text.startsWith('\t');
  late var _saved = text.codeLines;
  var _dirty = false;
  var _saving = false;
  String? _problem;
  var _dropped = false;
  var _discarded = false;

  late final _language = languageOf(widget.file.path);
  final _toolbar = MobileSelectionToolbarController(
    builder: ({required context, required anchors, required controller, required onDismiss, required onRefresh}) =>
        AdaptiveTextSelectionToolbar.buttonItems(
          anchors: anchors,
          buttonItems: [
            if (!controller.selection.isCollapsed) ...[
              ContextMenuButtonItem(
                type: ContextMenuButtonType.cut,
                onPressed: () {
                  controller.cut();
                  onDismiss();
                },
              ),
              ContextMenuButtonItem(
                type: ContextMenuButtonType.copy,
                onPressed: () {
                  controller.copy();
                  onDismiss();
                },
              ),
            ],
            ContextMenuButtonItem(
              type: ContextMenuButtonType.paste,
              onPressed: () {
                controller.paste();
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
    if (widget.file.unsaved case final kept?) {
      _saved = text.codeLines;
      text.text = kept;
      widget.file.unsaved = null;
      _dirty = true;
    }
    text
      ..addListener(_changed)
      ..addListener(userActivity.ping);
  }

  @override
  void dispose() {
    text
      ..removeListener(_changed)
      ..removeListener(userActivity.ping);
    _find.dispose();
    _keyboard.dispose();
    text.dispose();
    super.dispose();
  }

  void takeKeyboard() {
    if (isDesktop(context)) _keyboard.requestFocus();
  }

  void _changed() {
    final lines = text.codeLines;
    final dirty = !identical(lines, _saved) && !lines.equals(_saved);
    if (dirty == _dirty) return;
    setState(() => _dirty = dirty);
    dirty ? widget.browser.editing.add(widget.file) : widget.browser.editing.remove(widget.file);
    widget.browser.openedChanged();
  }

  Future<void> _save() async {
    if (_saving) return;
    final t = AppLocalizations.of(context);
    final lines = text.codeLines;
    setState(() {
      _saving = true;
      _problem = null;
    });
    final ok = await widget.browser.saveText(widget.file, text.text);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      _saved = lines;
      _changed();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.fileSavedOnServer)));
      return;
    }
    switch (widget.browser.problem) {
      case FileProblem.changed:
        final body = widget.file.halfWritten ? t.changedAfterCutOff : t.changedOnServerBody(widget.file.name);
        if (await _ask(t.changedOnServerTitle, body, t.saveAnyway, 'saveAnyway')) await _saveApproved();
      case FileProblem.notFound:
        if (await _ask(t.goneFromServerTitle, t.goneFromServerBody(widget.file.name), t.saveAnyway, 'saveAnyway')) {
          await _saveApproved();
        }
      case FileProblem.notEncodable:
        if (await _ask(t.saveUtf8Title, t.saveUtf8Body, t.saveUtf8, 'saveUtf8')) {
          widget.file.encoding = TextEncoding.utf8;
          await _save();
        }
      case final problem:
        setState(() {
          _dropped = problem == FileProblem.disconnected;
          _problem = [?browserProblemText(t, widget.browser), if (widget.file.halfWritten) t.fileHalfWritten].join(' ');
        });
    }
  }

  Future<void> _saveApproved() {
    widget.file.approveFound();
    return _save();
  }

  Future<bool> _ask(String title, String body, String action, String key) async {
    final t = AppLocalizations.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(key: ValueKey(key), onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    );
    return (yes ?? false) && mounted;
  }

  Future<void> _leave() async {
    if (!await confirmDiscard(context, widget.file.name) || !mounted) return;
    _discarded = true;
    Navigator.of(context).pop();
  }

  void _left() {
    if (_dirty && !_discarded) {
      widget.file.unsaved = text.text;
    } else {
      widget.browser.editing.remove(widget.file);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final language = _language;
    return PopScope(
      canPop: !_dirty || widget.inStrip,
      onPopInvokedWithResult: (didPop, _) {
        if (widget.inStrip) return;
        didPop ? _left() : _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !widget.inStrip,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!widget.inStrip)
                Text(
                  '${widget.file.name}${_dirty ? ' *' : ''}',
                  textDirection: TextDirection.ltr,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              Text(
                widget.file.path,
                textDirection: TextDirection.ltr,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: c.muted, fontFamily: 'JetBrainsMono'),
              ),
            ],
          ),
          actions: [
            IconButton(
              key: const ValueKey('editorFind'),
              tooltip: t.findInFile,
              onPressed: () => _find.value == null ? _find.findMode() : _find.close(),
              icon: const Icon(Icons.search_rounded),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, end: 12),
              child: FilledButton.icon(
                key: const ValueKey('saveFile'),
                onPressed: _dirty && !_saving ? _save : null,
                icon: _saving
                    ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.save_outlined, size: 18),
                label: Text(t.save),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (_problem != null)
                Container(
                  width: double.infinity,
                  color: c.danger.withValues(alpha: 0.1),
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _problem!,
                          key: const ValueKey('editorProblem'),
                          style: TextStyle(color: c.danger),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('saveAgain'),
                        onPressed: _saving ? null : _save,
                        child: Text(_dropped ? t.reconnectAndSave : t.tryAgain),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: CodeEditor(
                    key: const ValueKey('editorText'),
                    controller: text,
                    focusNode: _keyboard,
                    findController: _find,
                    toolbarController: _toolbar,
                    autofocus: isDesktop(context),
                    wordWrap: true,
                    autocompleteSymbols: false,
                    chunkAnalyzer: const NonCodeChunkAnalyzer(),
                    padding: const EdgeInsets.fromLTRB(10, 10, 16, 10),
                    style: CodeEditorStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 13.5,
                      fontHeight: 1.45,
                      textColor: c.ink,
                      backgroundColor: c.surface,
                      cursorColor: c.brand,
                      cursorLineColor: c.ink.withValues(alpha: 0.04),
                      selectionColor: c.brand.withValues(alpha: 0.28),
                      highlightColor: c.brandBright.withValues(alpha: 0.35),
                      codeTheme: language == null
                          ? null
                          : CodeHighlightTheme(
                              languages: {language.$1: CodeHighlightThemeMode(mode: language.$2, maxSize: 1024 * 1024)},
                              theme: codeColours(dark ? Brightness.dark : Brightness.light),
                            ),
                    ),
                    indicatorBuilder: (context, controller, _, notifier) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: DefaultCodeLineNumber(controller: controller, notifier: notifier),
                    ),
                    leadingDivider: VerticalDivider(width: 1, color: c.line),
                    findBuilder: (context, controller, _) => EditorFindBar(controller: controller),
                    shortcutOverrideActions: {
                      CodeShortcutSaveIntent: CallbackAction<CodeShortcutSaveIntent>(
                        onInvoke: (_) => _dirty ? _save() : null,
                      ),
                      if (_tabs)
                        CodeShortcutIndentIntent: CallbackAction<CodeShortcutIndentIntent>(
                          onInvoke: (_) => text.replaceSelection('\t'),
                        ),
                    },
                  ),
                ),
              ),
              Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: c.page,
                  border: Border(top: BorderSide(color: c.line)),
                ),
                child: ListenableBuilder(
                  listenable: text,
                  builder: (context, _) => Row(
                    children: [
                      Text(
                        t.lineOf(text.selection.extentIndex + 1, text.codeLines.length),
                        style: TextStyle(color: c.muted, fontSize: 12),
                      ),
                      const Spacer(),
                      Text(
                        [
                          widget.file.encoding == TextEncoding.latin1 ? 'Latin-1' : 'UTF-8',
                          if (widget.file.lineEnds.mixed)
                            t.mixedLineEnds
                          else if (widget.file.lineEnds.usual case '\r\n')
                            'CRLF'
                          else if (widget.file.lineEnds.usual case '\r')
                            'CR',
                        ].join('  ·  '),
                        style: TextStyle(color: c.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

bool isDesktop(BuildContext context) => switch (Theme.of(context).platform) {
  TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
  _ => false,
};

class EditorFindBar extends StatelessWidget implements PreferredSizeWidget {
  const EditorFindBar({super.key, required this.controller});

  final CodeFindController controller;

  static const _height = 46.0;

  @override
  Size get preferredSize => Size.fromHeight(controller.value == null ? 0 : _height);

  @override
  Widget build(BuildContext context) {
    final value = controller.value;
    if (value == null) return const SizedBox.shrink();
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final result = value.result;
    Widget button(String key, String tooltip, IconData icon, VoidCallback? onPressed) => IconButton(
      key: ValueKey(key),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      iconSize: 19,
      onPressed: onPressed,
      icon: Icon(icon),
    );
    return Container(
      height: _height,
      padding: const EdgeInsets.fromLTRB(12, 5, 6, 5),
      decoration: BoxDecoration(
        color: c.page,
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): controller.close,
                  const SingleActivator(LogicalKeyboardKey.enter, shift: true): controller.previousMatch,
                },
                child: TextField(
                  key: const ValueKey('editorFindInput'),
                  controller: controller.findInputController,
                  focusNode: controller.findInputFocusNode,
                  onSubmitted: (_) {
                    controller.nextMatch();
                    controller.findInputFocusNode.requestFocus();
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    hintText: t.findInFile,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (value.option.pattern.isNotEmpty)
            Text(
              result == null || result.matches.isEmpty ? '0' : '${result.index + 1}/${result.matches.length}',
              key: const ValueKey('editorMatches'),
              style: TextStyle(color: c.muted, fontSize: 12.5),
            ),
          button(
            'findPrevious',
            t.findPrevious,
            Icons.keyboard_arrow_up_rounded,
            result == null || result.matches.isEmpty ? null : controller.previousMatch,
          ),
          button(
            'findNext',
            t.findNext,
            Icons.keyboard_arrow_down_rounded,
            result == null || result.matches.isEmpty ? null : controller.nextMatch,
          ),
          button('findClose', t.close, Icons.close_rounded, controller.close),
        ],
      ),
    );
  }
}
