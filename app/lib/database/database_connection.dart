import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

enum DatabaseProblem {
  disconnected,
  forwardingOff,
  noFreeChannel,
  unreachable,
  noAddress,
  timeout,
  refused,
  cutOff,
  stopFailed,
  copyUnsupported,
  signInUnsupported,
}

class DatabaseException implements Exception {
  const DatabaseException(this.problem, [this.detail = '']);

  final DatabaseProblem problem;
  final String detail;

  @override
  String toString() => 'DatabaseException(${problem.name})';
}

typedef Dial = Future<Socket> Function();

typedef DatabaseSignIn = ({String username, String password, String database});

enum RelationKind { table, view }

typedef Relation = ({String id, String schema, String name, RelationKind kind});

typedef RelationColumn = ({String name, String type, bool required, bool isKey});

typedef RowOrder = ({String column, bool descending});

class RunLimits {
  const RunLimits({
    this.rows = 1000,
    this.messages = 1000,
    this.bytes = 16 * 1024 * 1024,
    this.bytesInCell = 100 * 1000,
  });

  final int rows;
  final int messages;
  final int bytes;
  final int bytesInCell;
}

typedef ResultColumn = ({String name, bool isNumber});

sealed class RunPart {
  const RunPart();
}

class ResultTable extends RunPart {
  ResultTable(this.columns);

  final List<ResultColumn> columns;
  final rows = <List<String?>>[];
  final _cut = <(int, int)>{};
  int total = 0;

  bool get isWhole => rows.length == total;
  bool isCut(int row, int column) => _cut.contains((row, column));
}

class CommandDone extends RunPart {
  const CommandDone(this.tag, {this.affected});

  final String tag;
  final int? affected;
}

class DatabaseMessage extends RunPart {
  const DatabaseMessage(this.text, {required this.isError, this.detail = '', this.hint = '', this.line});

  final String text;
  final String detail;
  final String hint;
  final bool isError;
  final int? line;
}

class StatementStopped extends DatabaseMessage {
  const StatementStopped() : super('', isError: true);
}

class RunOutput {
  RunOutput({this.limits = const RunLimits()});

  final RunLimits limits;
  final parts = <RunPart>[];
  ResultTable? _table;
  var _bytes = 0;
  var _messages = 0;

  Iterable<ResultTable> get tables => parts.whereType<ResultTable>();
  DatabaseMessage? get error => parts.whereType<DatabaseMessage>().where((message) => message.isError).firstOrNull;

  void startTable(List<ResultColumn> columns) => parts.add(_table = ResultTable(columns));

  void row(List<Uint8List?> cells) {
    final table = _table!;
    table.total++;
    final row = table.rows.length;
    if (row < table.total - 1 || row >= limits.rows || _bytes >= limits.bytes) return;
    table.rows.add([
      for (final (column, cell) in cells.indexed)
        if (cell == null) null else _textOf(cell, onCut: () => table._cut.add((row, column))),
    ]);
  }

  String _textOf(Uint8List cell, {required void Function() onCut}) {
    var end = cell.length;
    final most = min(limits.bytesInCell, limits.bytes - _bytes);
    _bytes += min(end, most);
    if (end > most) {
      end = most;
      while (end > 0 && cell[end] & 0xc0 == 0x80) {
        end--;
      }
      onCut();
    }
    return utf8.decode(Uint8List.sublistView(cell, 0, end), allowMalformed: true);
  }

  void countRows(int total) => _table!.total = total;

  void finish(String tag, {int? affected}) {
    if (_table == null && _allowsMessage()) parts.add(CommandDone(tag, affected: affected));
    _table = null;
  }

  void message(DatabaseMessage message) {
    if (message.isError) _table = null;
    final isOutcome = message is StatementStopped || message.isError && error == null;
    if (isOutcome || _allowsMessage()) parts.add(message);
  }

  bool _allowsMessage() => _messages++ < limits.messages;

  void markCut(ResultTable table, int row, int column, String shorter) {
    table.rows[row][column] = shorter;
    table._cut.add((row, column));
  }
}

abstract class DatabaseConnection {
  Future<void> get closed;
  bool get isOpen;
  bool get inTransaction;
  bool get isRunning;

  Future<void> run(String sql, RunOutput output);
  Future<void> stop();
  void close();

  Future<String?> currentDatabase();
  Future<List<String>> databases();
  Future<List<Relation>> relations();
  Future<List<RelationColumn>> columnsOf(Relation relation);
  Future<ResultTable> rowsOf(
    Relation relation,
    List<RelationColumn> columns, {
    String filter = '',
    RowOrder? order,
    required int offset,
    required int count,
  });
}
