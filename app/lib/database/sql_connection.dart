import 'dart:math';

import 'database_connection.dart';

abstract class SqlConnection extends DatabaseConnection {
  static const _mostCharactersInBrowsedCell = 10000;
  static const _mostCharactersInBrowsedPage = 16 * 1000 * 1000;
  static const _mostBytesInCharacter = 4;

  String quoted(String name);
  String startOfCell(RelationColumn column, String cell, int characters);
  String page({required int offset, required int count, required bool isSorted}) => 'LIMIT $count OFFSET $offset';

  Future<List<List<String?>>> ask(String sql) async {
    final output = RunOutput(limits: const RunLimits(rows: 50000));
    await run(sql, output);
    return _tableIn(output).rows;
  }

  static ResultTable _tableIn(RunOutput output) => switch (output.error) {
    null => output.tables.single,
    final error => throw DatabaseException(DatabaseProblem.refused, error.text),
  };

  @override
  Future<ResultTable> rowsOf(
    Relation relation,
    List<RelationColumn> columns, {
    String filter = '',
    RowOrder? order,
    required int offset,
    required int count,
  }) async {
    final cells = count * max<int>(1, columns.length);
    final mostInCell = min<int>(_mostCharactersInBrowsedCell, _mostCharactersInBrowsedPage ~/ cells);
    final shown = [
      for (final column in columns)
        '${startOfCell(column, 't.${quoted(column.name)}', mostInCell + 1)} AS ${quoted(column.name)}',
    ];
    final sorted = [
      if (order != null) 't.${quoted(order.column)}${order.descending ? ' DESC' : ''}',
      for (final column in columns)
        if (column.isKey && column.name != order?.column) 't.${quoted(column.name)}',
    ];
    final output = RunOutput(
      limits: RunLimits(rows: count, bytes: cells * (mostInCell + 1) * _mostBytesInCharacter),
    );
    await run(
      [
        'SELECT ${shown.join(', ')}',
        'FROM ${quoted(relation.schema)}.${quoted(relation.name)} AS t',
        if (filter.trim().isNotEmpty) 'WHERE (\n$filter\n)',
        if (sorted.isNotEmpty) 'ORDER BY ${sorted.join(', ')}',
        page(offset: offset, count: count, isSorted: sorted.isNotEmpty),
      ].join('\n'),
      output,
    );
    final table = _tableIn(output);
    for (final (row, cells) in table.rows.indexed) {
      for (final (column, cell) in cells.indexed) {
        if (cell == null || cell.length <= mostInCell) continue;
        final characters = cell.runes;
        if (characters.length <= mostInCell) continue;
        output.markCut(table, row, column, String.fromCharCodes(characters.take(mostInCell)));
      }
    }
    return table;
  }
}
