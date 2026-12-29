import 'dart:math' show min;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/sql.dart';

import '../activity.dart';
import '../database/database_connection.dart';
import '../database/database_editor.dart';
import '../database/server_databases.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'database_parts.dart';
import 'database_texts.dart';
import 'file_editor_page.dart' show codeStyle, codeToolbar, isDesktop;
import 'file_texts.dart';
import 'panel_parts.dart';
import 'result_grid.dart';

class DatabaseQuery extends StatefulWidget {
  const DatabaseQuery({super.key, required this.database, this.back});

  final OpenDatabase database;
  final Widget? back;

  @override
  State<DatabaseQuery> createState() => _DatabaseQueryState();
}

class _DatabaseQueryState extends State<DatabaseQuery> {
  static const _leastEditor = 96.0;
  static const _leastResults = 120.0;
  static const _usualShare = 0.4;

  late final _sql = CodeLineEditingController.fromText(widget.database.sql);
  final _keyboard = FocusNode(debugLabel: 'sqlEditor');
  final _toolbar = codeToolbar();
  double? _editorHeight;
  (RunOutput, DatabaseMessage?)? _chosenIn;
  RunPart? _chosen;

  DatabaseEditor get _editor => widget.database.editor;

  @override
  void initState() {
    super.initState();
    _sql.addListener(_typed);
  }

  @override
  void dispose() {
    _sql.dispose();
    _keyboard.dispose();
    super.dispose();
  }

  void _typed() {
    userActivity.ping();
    widget.database.sql = _sql.text;
  }

  void _run() => _editor.run(_sql.text);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final c = context.colors;
      final most = (box.maxHeight - _leastResults).clamp(_leastEditor, double.infinity);
      final height = (_editorHeight ?? box.maxHeight * _usualShare).clamp(_leastEditor, most);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: min(height, box.maxHeight * 0.7), child: _text(context)),
          MouseRegion(
            cursor: SystemMouseCursors.resizeRow,
            child: GestureDetector(
              key: const ValueKey('queryDivider'),
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragUpdate: (d) =>
                  setState(() => _editorHeight = (height + d.delta.dy).clamp(_leastEditor, most)),
              child: SizedBox(
                height: 7,
                child: Center(child: Container(height: 1, color: c.line)),
              ),
            ),
          ),
          Expanded(
            child: ListenableBuilder(listenable: _editor, builder: (context, _) => _results(context)),
          ),
        ],
      );
    },
  );

  Widget _text(BuildContext context) {
    final c = context.colors;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: CallbackShortcuts(
        bindings: {_LeavesControlEnter._runs: _run, const SingleActivator(LogicalKeyboardKey.f5): _run},
        child: CodeEditor(
          key: const ValueKey('sqlText'),
          controller: _sql,
          focusNode: _keyboard,
          autofocus: isDesktop(context),
          wordWrap: true,
          autocompleteSymbols: false,
          chunkAnalyzer: const NonCodeChunkAnalyzer(),
          toolbarController: _toolbar,
          shortcutsActivatorsBuilder: const _LeavesControlEnter(),
          padding: const EdgeInsets.fromLTRB(10, 10, 16, 10),
          style: codeStyle(context, language: ('sql', langSql)),
          indicatorBuilder: (context, controller, _, notifier) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: DefaultCodeLineNumber(controller: controller, notifier: notifier),
          ),
          leadingDivider: VerticalDivider(width: 1, color: c.line),
        ),
      ),
    );
  }

  Widget _results(BuildContext context) {
    final t = AppLocalizations.of(context);
    final output = _editor.output;
    final shown = output == null ? null : _shownOf(output);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _bar(context, output, shown),
        if (_editor.lost case final lost?)
          DatabaseProblemBar(
            text: [
              databaseErrorText(t, _editor.problem ?? const DatabaseException(DatabaseProblem.cutOff)),
              ?switch (lost) {
                LostWork.nothing => null,
                LostWork.openTransaction => t.transactionLost,
                LostWork.unknown => t.statementUnknown,
              },
            ].join(' '),
            action: t.reconnect,
            onAction: _editor.running ? null : _editor.reconnect,
          )
        else if (_editor.problem case final problem?)
          DatabaseProblemBar(text: databaseErrorText(t, problem)),
        Expanded(
          child: switch (shown) {
            null => const SizedBox.shrink(),
            final ResultTable table => ResultGrid(table: table),
            _ => _Messages(output!),
          },
        ),
      ],
    );
  }

  RunPart? _shownOf(RunOutput output) {
    if (_chosenIn == (output, output.error)) return _chosen;
    return output.error ?? output.tables.lastOrNull ?? output.parts.lastOrNull;
  }

  Widget _bar(BuildContext context, RunOutput? output, RunPart? shown) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final muted = TextStyle(color: c.muted, fontSize: 12.5);
    final tables = output?.tables.toList() ?? const <ResultTable>[];
    final messages = output?.parts.where((part) => part is! ResultTable).toList() ?? const <RunPart>[];
    final running = _editor.running;
    return Container(
      color: c.well,
      padding: EdgeInsetsDirectional.fromSTEB(widget.back == null ? 12 : 4, 6, 12, 6),
      child: Row(
        children: [
          ?widget.back,
          if (running)
            OutlinedButton.icon(
              key: const ValueKey('stopQuery'),
              onPressed: _editor.stopping || _editor.wasLost ? null : _editor.stop,
              icon: const Icon(Icons.stop_rounded, size: 18),
              label: Text(t.stopQuery),
            )
          else
            FilledButton.icon(
              key: const ValueKey('runQuery'),
              onPressed: _editor.wasLost ? null : _run,
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text(t.runSnippet),
            ),
          const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 8,
                children: [
                  if (tables.length > 1 || tables.isNotEmpty && messages.isNotEmpty) ...[
                    for (final (index, table) in tables.indexed)
                      _part(output!, table, t.resultNumber(index + 1), selected: identical(shown, table)),
                    if (messages.isNotEmpty)
                      _part(output!, messages.last, t.queryMessages, selected: shown is! ResultTable),
                  ],
                  if (shown is ResultTable) Text(_countOf(t, shown), key: const ValueKey('resultCount'), style: muted),
                  if (_editor.took case final took?) Text(ltr(_secondsOf(took)), style: muted),
                  if (_editor.inTransaction) Text(t.transactionOpen, style: muted.copyWith(color: c.brand)),
                ],
              ),
            ),
          ),
          if (shown is ResultTable && shown.rows.isNotEmpty && !running)
            IconButton(
              key: const ValueKey('copyResult'),
              tooltip: t.copyResult,
              icon: const Icon(Icons.copy_rounded, size: 19),
              onPressed: () => _copy(shown),
            ),
        ],
      ),
    );
  }

  Widget _part(RunOutput output, RunPart part, String name, {required bool selected}) => ChoiceChip(
    label: Text(name),
    selected: selected,
    showCheckmark: false,
    onSelected: (_) => setState(() {
      _chosenIn = (output, output.error);
      _chosen = part;
    }),
  );

  static String _countOf(AppLocalizations t, ResultTable table) =>
      table.isWhole ? t.rowCount(table.total) : t.rowsOfTotal(table.rows.length, table.total);

  static String _secondsOf(Duration took) =>
      took.inMilliseconds < 1000 ? '${took.inMilliseconds} ms' : '${(took.inMilliseconds / 1000).toStringAsFixed(1)} s';

  Future<void> _copy(ResultTable table) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(
      ClipboardData(
        text: asTabSeparated([
          [for (final column in table.columns) column.name],
          for (var row = 0; row < table.rows.length; row++) shownRow(table, row),
        ]),
      ),
    );
    final done = table.isWhole ? t.copied : '${t.copied}: ${_countOf(t, table)}';
    messenger.showSnackBar(SnackBar(content: Text(done)));
  }
}

class _LeavesControlEnter extends DefaultCodeShortcutsActivatorsBuilder {
  const _LeavesControlEnter();

  static const _runs = SingleActivator(LogicalKeyboardKey.enter, control: true);

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) => [
    for (final activator in super.build(type) ?? const <ShortcutActivator>[])
      if (activator is! SingleActivator || activator.trigger != _runs.trigger || !activator.control) activator,
  ];
}

class _Messages extends StatelessWidget {
  const _Messages(this.output);

  final RunOutput output;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          for (final part in output.parts)
            ?switch (part) {
              ResultTable() => null,
              CommandDone(tag: '', affected: null) => _line('', c.muted, above: t.statementDone),
              CommandDone(:final tag, affected: null) => _line(tag, c.muted),
              CommandDone(:final tag, :final affected?) => _line(tag, c.muted, above: t.rowsAffected(affected)),
              StatementStopped() => _line('', c.danger, above: t.statementStopped),
              DatabaseMessage(:final text, :final detail, :final hint, :final isError, :final line) => _line(
                [text, detail, hint].where((part) => part.isNotEmpty).join('\n'),
                isError ? c.danger : c.ink,
                above: line == null ? null : t.errorAtLine(line),
              ),
            },
        ],
      ),
    );
  }

  Widget _line(String text, Color color, {String? above}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (above != null)
          Text(
            above,
            style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12.5),
          ),
        if (text.isNotEmpty)
          Text(
            text,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.left,
            style: panelCode.copyWith(color: color, height: 1.45),
          ),
      ],
    ),
  );
}
