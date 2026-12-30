import 'dart:async';

import 'package:tildeck_mssql/tildeck_mssql.dart';

import 'channel_socket.dart';
import 'database_connection.dart';
import 'sql_connection.dart';

class MssqlConnection extends SqlConnection {
  MssqlConnection._(this._client, this._signIn, this._limit);

  final MssqlClient _client;
  final DatabaseSignIn _signIn;
  final Duration _limit;

  static Future<MssqlConnection> open(
    ChannelSocket dialled,
    DatabaseSignIn signIn, {
    Duration limit = const Duration(seconds: 15),
  }) async {
    final (:username, :password, :database) = signIn;
    final client = MssqlClient(dialled, username: username, password: password, database: database);
    try {
      await client.opened.timeout(limit);
      return MssqlConnection._(client, signIn, limit);
    } on MssqlRefusal catch (e) {
      throw DatabaseException(e.byServer ? DatabaseProblem.refused : DatabaseProblem.cutOff, e.text);
    } on TimeoutException {
      client.close();
      throw const DatabaseException(DatabaseProblem.timeout);
    }
  }

  static const _driverStillWaits = Duration(seconds: 4);

  Completer<void>? _running;
  Future<void>? _stopping;
  DatabaseProblem? _endedBy;
  late String _database = _signIn.database;
  var _inTransaction = false;

  @override
  Future<void> get closed => _client.closed;

  @override
  bool get isOpen => _client.isOpen;

  @override
  bool get isRunning => _running != null;

  @override
  bool get inTransaction => isOpen && _inTransaction;

  @override
  Future<void> run(String sql, RunOutput output) async {
    if (isRunning) throw StateError('a statement is still running');
    final running = _running = Completer<void>();
    try {
      await _send(sql, output);
      if (isOpen && output.parts.isEmpty) output.finish('');
    } finally {
      running.complete();
      _running = null;
      _stopping = null;
    }
    _requireOpen();
  }

  void _requireOpen() {
    if (!isOpen) throw DatabaseException(_endedBy ?? DatabaseProblem.cutOff);
  }

  Future<void> _send(String sql, RunOutput output) async {
    final usable = await _client.run(
      sql,
      rows: output.limits.rows,
      messages: output.limits.messages,
      bytes: output.limits.bytes,
      bytesInCell: output.limits.bytesInCell,
      onEvent: (event) => _show(event, output),
    );
    if (!usable) close();
  }

  static void _show(MssqlEvent event, RunOutput output) {
    switch (event) {
      case MssqlColumns(:final columns):
        output.startTable(columns);
      case MssqlRow(:final cells):
        output.row(cells);
      case MssqlRowCount(:final total, :final isWhole):
        output.countRows(total);
        if (isWhole) output.finish('');
      case MssqlAffected(:final rows):
        output.finish('', affected: rows);
      case MssqlMessage(:final text, :final isError):
        output.message(DatabaseMessage(text, isError: isError));
      case MssqlStopped():
        output.message(const StatementStopped());
    }
  }

  @override
  Future<void> stop() async {
    final running = _running;
    if (running != null) await (_stopping ??= _stop(running));
  }

  Future<void> _stop(Completer<void> running) async {
    _endedBy = DatabaseProblem.stopFailed;
    _client.stop();
    await running.future.timeout(_driverStillWaits, onTimeout: close);
    if (isOpen) _endedBy = null;
  }

  @override
  void close() => _client.close();

  static const _transactions = 'transactions';
  static const _databaseName = 'database';

  @override
  Future<String?> currentDatabase() async {
    final output = RunOutput();
    try {
      await _send('SELECT @@TRANCOUNT AS $_transactions, DB_NAME() AS [$_databaseName]', output).timeout(_limit);
    } on TimeoutException {
      _endedBy = DatabaseProblem.timeout;
      close();
    }
    _requireOpen();
    if (output.tables.firstOrNull case ResultTable(
      columns: [(name: _transactions, isNumber: _), (name: _databaseName, isNumber: _)],
      rows: [[final transactions?, final database?]],
    )) {
      _inTransaction = transactions != '0';
      _database = database;
    } else if (output.tables.every((table) => table.rows.isEmpty)) {
      _inTransaction = true;
    }
    return _database;
  }

  @override
  Future<List<String>> databases() async => [
    for (final [name!] in await ask(
      'SELECT name FROM sys.databases WHERE HAS_DBACCESS(name) = 1 '
      "ORDER BY CASE WHEN name IN ('master', 'model', 'msdb', 'tempdb') THEN 1 ELSE 0 END, name",
    ))
      name,
  ];

  @override
  Future<List<Relation>> relations() async => [
    for (final [id!, schema!, name!, type!] in await ask(
      'SELECT o.object_id, s.name, o.name, o.type FROM sys.objects o JOIN sys.schemas s ON s.schema_id = o.schema_id '
      "WHERE o.type IN ('U', 'V') AND o.is_ms_shipped = 0 ORDER BY s.name, o.name",
    ))
      (id: id, schema: schema, name: name, kind: type.trim() == 'V' ? RelationKind.view : RelationKind.table),
  ];

  static const _ofClr = 240;

  @override
  Future<List<RelationColumn>> columnsOf(Relation relation) async => [
    for (final [name!, type!, isNullable!, isKey!] in await ask(
      "SELECT c.name, type.name + CASE WHEN type.name IN ('decimal', 'numeric') "
      "THEN CONCAT('(', c.precision, ',', c.scale, ')') "
      "WHEN type.name IN ('time', 'datetime2', 'datetimeoffset') THEN CONCAT('(', c.scale, ')') "
      "WHEN type.name NOT IN ('char', 'varchar', 'nchar', 'nvarchar', 'binary', 'varbinary') THEN '' "
      "WHEN c.max_length = -1 THEN '(max)' "
      "WHEN type.name LIKE 'n%' THEN CONCAT('(', c.max_length / 2, ')') "
      "ELSE CONCAT('(', c.max_length, ')') END, c.is_nullable, "
      'CASE WHEN EXISTS (SELECT 1 FROM sys.indexes i JOIN sys.index_columns k ON k.object_id = i.object_id '
      'AND k.index_id = i.index_id WHERE i.is_primary_key = 1 AND i.object_id = c.object_id '
      'AND k.column_id = c.column_id) THEN 1 ELSE 0 END '
      'FROM sys.columns c CROSS APPLY '
      "(SELECT ISNULL(TYPE_NAME(IIF(c.system_type_id = $_ofClr, c.user_type_id, c.system_type_id)), '') AS name) AS type "
      'WHERE c.object_id = ${relation.id} ORDER BY c.column_id',
    ))
      (name: name, type: type, required: isNullable == '0', isKey: isKey == '1'),
  ];

  static final _long = RegExp(r'^(n?(var)?char|n?text|(var)?binary|image)\b');
  static final _document = RegExp(r'^(xml|json|vector)\b');
  static final _shape = RegExp(r'^(geometry|geography)$');

  @override
  String startOfCell(RelationColumn column, String cell, int characters) => switch (column.type) {
    final type when _long.hasMatch(type) => 'SUBSTRING($cell, 1, $characters)',
    final type when _document.hasMatch(type) => 'SUBSTRING(CONVERT(nvarchar(max), $cell), 1, $characters)',
    final type when _shape.hasMatch(type) => 'SUBSTRING(CONVERT(varbinary(max), $cell), 1, $characters)',
    _ => cell,
  };

  @override
  String page({required int offset, required int count, required bool isSorted}) =>
      '${isSorted ? '' : 'ORDER BY (SELECT NULL) '}OFFSET $offset ROWS FETCH NEXT $count ROWS ONLY';

  @override
  String quoted(String name) => '[${name.replaceAll(']', ']]')}]';
}
