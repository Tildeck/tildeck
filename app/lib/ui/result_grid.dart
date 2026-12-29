import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:two_dimensional_scrollables/two_dimensional_scrollables.dart';

import '../database/database_connection.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'database_texts.dart';
import 'panel_parts.dart';

class ResultGrid extends StatefulWidget {
  const ResultGrid({super.key, required this.table, this.order, this.onSort});

  final ResultTable table;
  final RowOrder? order;
  final ValueChanged<String>? onSort;

  @override
  State<ResultGrid> createState() => _ResultGridState();
}

class _ResultGridState extends State<ResultGrid> {
  static const _rowHeight = 30.0;
  static const _narrowest = 64.0;
  static const _widest = 380.0;
  static const _rowsMeasured = 60;
  static const _padding = EdgeInsets.symmetric(horizontal: 10);

  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  late List<double> _widths = _measured();
  late int _rowsWhenMeasured = widget.table.rows.length;

  ResultTable get _table => widget.table;

  @override
  void didUpdateWidget(ResultGrid old) {
    super.didUpdateWidget(old);
    final isOther = old.table != _table;
    if (isOther || _rowsWhenMeasured < _rowsMeasured && _table.rows.length > _rowsWhenMeasured) {
      _widths = _measured();
      _rowsWhenMeasured = _table.rows.length;
    }
    if (isOther && _vertical.hasClients) _vertical.jumpTo(0);
  }

  @override
  void dispose() {
    _vertical.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  List<double> _measured() {
    final painter = TextPainter(
      text: const TextSpan(text: '0', style: panelCode),
      textDirection: TextDirection.ltr,
    )..layout();
    final letter = painter.width;
    painter.dispose();
    return [
      for (final (index, column) in _table.columns.indexed)
        (_padding.horizontal +
                letter *
                    _table.rows
                        .take(_rowsMeasured)
                        .fold(
                          column.name.length + (widget.onSort == null ? 1 : 3),
                          (most, row) => max(most, (row[index] ?? 'NULL').length + 1),
                        ))
            .clamp(_narrowest, _widest),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final line = BorderSide(color: c.line);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Scrollbar(
        controller: _vertical,
        notificationPredicate: (notification) => notification.metrics.axis == Axis.vertical,
        child: Scrollbar(
          controller: _horizontal,
          notificationPredicate: (notification) => notification.metrics.axis == Axis.horizontal,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: TableView.builder(
              verticalDetails: ScrollableDetails.vertical(controller: _vertical),
              horizontalDetails: ScrollableDetails.horizontal(controller: _horizontal),
              diagonalDragBehavior: DiagonalDragBehavior.weightedEvent,
              pinnedRowCount: 1,
              columnCount: _table.columns.length,
              rowCount: _table.rows.length + 1,
              columnBuilder: (column) => TableSpan(
                extent: FixedTableSpanExtent(_widths[column]),
                foregroundDecoration: TableSpanDecoration(border: TableSpanBorder(trailing: line)),
              ),
              rowBuilder: (row) => TableSpan(
                extent: const FixedTableSpanExtent(_rowHeight),
                backgroundDecoration: TableSpanDecoration(
                  color: row == 0 ? c.well : c.surface,
                  border: TableSpanBorder(trailing: line),
                ),
              ),
              cellBuilder: (context, at) => TableViewCell(
                child: at.row == 0 ? _heading(context, at.column) : _cell(context, at.row - 1, at.column),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _heading(BuildContext context, int index) {
    final c = context.colors;
    final column = _table.columns[index];
    final sorted = widget.order?.column == column.name ? widget.order : null;
    final onSort = widget.onSort;
    return Semantics(
      button: onSort != null,
      child: InkWell(
        key: ValueKey('column-$index'),
        onTap: onSort == null ? null : () => onSort(column.name),
        child: Padding(
          padding: _padding,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  visibleValue(column.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: panelCode.copyWith(fontWeight: FontWeight.w700, color: c.ink),
                ),
              ),
              if (sorted != null)
                Icon(
                  sorted.descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                  size: 15,
                  color: c.brand,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cell(BuildContext context, int row, int column) {
    final c = context.colors;
    final value = _table.rows[row][column];
    final isCut = _table.isCut(row, column);
    return GestureDetector(
      onSecondaryTapUp: (details) => _menu(row, column, details.globalPosition),
      onLongPressStart: (details) => _menu(row, column, details.globalPosition),
      child: InkWell(
        key: ValueKey('cell-$row-$column'),
        canRequestFocus: false,
        onTap: () => _show(row, column),
        child: Container(
          alignment: _table.columns[column].isNumber ? Alignment.centerRight : Alignment.centerLeft,
          padding: _padding,
          child: Text(
            value == null ? 'NULL' : '${visibleValue(value)}${isCut && value.length <= 300 ? '\u2026' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: value == null
                ? panelCode.copyWith(color: c.muted, fontStyle: FontStyle.italic)
                : panelCode.copyWith(color: c.ink),
          ),
        ),
      ),
    );
  }

  Future<void> _menu(int row, int column, Offset at) async {
    final t = AppLocalizations.of(context);
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final values = await showMenu<Iterable<String?>>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          key: const ValueKey('copyValue'),
          value: [shownRow(_table, row)[column]],
          child: Text(t.copyValue),
        ),
        PopupMenuItem(key: const ValueKey('copyRow'), value: shownRow(_table, row), child: Text(t.copyRow)),
      ],
    );
    if (values == null) return;
    await Clipboard.setData(ClipboardData(text: values.length == 1 ? values.single ?? '' : asTabSeparated([values])));
  }

  Future<void> _show(int row, int column) {
    final table = _table;
    return showDialog<void>(
      context: context,
      builder: (context) {
        final t = AppLocalizations.of(context);
        final c = context.colors;
        final value = table.rows[row][column];
        final name = visibleValue(table.columns[column].name);
        return AlertDialog(
          title: Text(name, textDirection: TextDirection.ltr, style: panelCode.copyWith(fontSize: 16)),
          content: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 280, maxWidth: 640),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (table.isCut(row, column))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(t.valueCut, style: TextStyle(color: c.muted)),
                  ),
                Flexible(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      value ?? 'NULL',
                      key: const ValueKey('wholeValue'),
                      textDirection: TextDirection.ltr,
                      style: value == null
                          ? panelCode.copyWith(color: c.muted, fontStyle: FontStyle.italic)
                          : panelCode.copyWith(color: c.ink, height: 1.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (value != null)
              TextButton(
                key: const ValueKey('copyWholeValue'),
                onPressed: () => Clipboard.setData(ClipboardData(text: shownRow(table, row)[column]!)),
                child: Text(t.copy),
              ),
            TextButton(onPressed: () => Navigator.pop(context), child: Text(t.closeSession)),
          ],
        );
      },
    );
  }
}
