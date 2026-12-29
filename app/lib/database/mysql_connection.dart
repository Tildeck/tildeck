import 'dart:async';
import 'dart:io';

import 'package:mysql_dart/exception.dart';
import 'package:mysql_dart/mysql_dart.dart';

import 'channel_socket.dart';
import 'database_connection.dart';
import 'mysql_results.dart';
import 'sql_connection.dart';

class MysqlConnection extends SqlConnection {
  MysqlConnection._(this._dial, this._signIn, this._socket, this._results, this._connection, this._id, this._limit)
    : _database = _signIn.database {
    _connection.onClose(_ended);
  }

  final Dial _dial;
  final DatabaseSignIn _signIn;
  final ChannelSocket _socket;
  final MysqlResults _results;
  final MySQLConnection _connection;
  final String _id;
  final Duration _limit;
  String _database;

  static const _untilNextStatementIsStopped = Duration(milliseconds: 500);

  static Future<MysqlConnection> open(
    ChannelSocket dialled,
    Dial dial,
    DatabaseSignIn signIn, {
    Duration limit = const Duration(seconds: 15),
  }) async {
    final results = MysqlResults();
    dialled.hearThrough(results);
    try {
      final connection = await _signInOver(dialled, signIn, limit, database: signIn.database);
      await connection.execute('SET NAMES utf8mb4').timeout(limit);
      final id = (await connection.execute('SELECT CONNECTION_ID()').timeout(limit)).rows.single.colAt(0)!;
      return MysqlConnection._(dial, signIn, dialled, results, connection, id, limit);
    } catch (e) {
      dialled.destroy();
      throw _problemOf(e);
    }
  }

  static DatabaseException _problemOf(Object error) {
    if (error is TimeoutException) return const DatabaseException(DatabaseProblem.timeout);
    final text = error is MySQLException ? error.message : '';
    if (error is MySQLServerException) return DatabaseException(DatabaseProblem.refused, text);
    final method = _unknownMethod.firstMatch(text)?[1];
    return method == null
        ? DatabaseException(DatabaseProblem.cutOff, text)
        : DatabaseException(DatabaseProblem.signInUnsupported, method);
  }

  static final _unknownMethod = RegExp(r'^Unsupported auth plugin name: (.*)$');

  static Future<MySQLConnection> _signInOver(
    Socket socket,
    DatabaseSignIn signIn,
    Duration limit, {
    String? database,
  }) async {
    final connection = await IOOverrides.runZoned(
      () => MySQLConnection.createConnection(
        host: _neverResolved,
        port: 0,
        userName: signIn.username,
        password: signIn.password,
        databaseName: database,
        secure: false,
        allowPublicKeyRetrieval: true,
      ),
      socketConnect: (host, port, {sourceAddress, sourcePort = 0, timeout}) async => socket,
    );
    await connection.connect(timeoutMs: limit.inMilliseconds, setCharsetOnConnect: false);
    return connection;
  }

  static const _neverResolved = 'none.invalid';

  final _closed = Completer<void>();
  Completer<void>? _running;
  Future<void>? _stopping;
  var _stopWasSent = false;
  DatabaseProblem? _endedBy;

  void _ended() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  String get database => _database;

  @override
  Future<void> get closed => _closed.future;

  @override
  bool get isOpen => !_closed.isCompleted && _connection.connected;

  @override
  bool get isRunning => _running != null;

  @override
  bool get inTransaction => isOpen && _results.inTransaction;

  @override
  Future<void> run(String sql, RunOutput output) async {
    if (isRunning) throw StateError('a statement is still running');
    final running = _running = Completer<void>();
    try {
      if (isOpen) await _send(sql, output).whenComplete(running.complete);
      await _stopping;
      final hasMore = output.error != null || _results.warnings > 0 || _stopWasSent;
      if (isOpen && hasMore) await _tellWarnings(output);
      if (isOpen && _mayChooseDatabase.hasMatch(sql)) {
        if (await _answerTo('SELECT DATABASE() LIMIT 1') case [[final chosen?]]) _database = chosen;
      }
    } finally {
      _stopping = null;
      _stopWasSent = false;
      _running = null;
    }
    if (!isOpen) throw DatabaseException(_endedBy ?? DatabaseProblem.cutOff);
  }

  Future<void> _send(String sql, RunOutput output) async {
    _results.listen(output);
    try {
      await _connection.execute(sql);
    } catch (e) {
      final text = e is MySQLException ? e.message : '$e';
      if (isOpen && output.error == null) output.message(DatabaseMessage(text, isError: true));
    } finally {
      _results.rest();
    }
  }

  Future<void> _tellWarnings(RunOutput output) async {
    for (final [level, code, text] in await _answerTo('SHOW WARNINGS')) {
      final message = DatabaseMessage(MysqlResults.messageOf('$level', '$code', '$text'), isError: false);
      if (message.text != output.error?.text) output.message(message);
    }
  }

  static final _mayChooseDatabase = RegExp(r'\b(use|execute)\b', caseSensitive: false);

  Future<List<List<String?>>> _answerTo(String question) async {
    final output = RunOutput();
    try {
      await _send(question, output).timeout(_limit);
    } on TimeoutException {
      _endedBy = DatabaseProblem.timeout;
      close();
    }
    return output.tables.firstOrNull?.rows ?? const [];
  }

  @override
  Future<void> stop() async {
    final running = _running;
    if (running == null || running.isCompleted) return;
    await (_stopping ??= _stop(running));
  }

  Future<void> _stop(Completer<void> running) async {
    final dialled = _dial();
    try {
      await _killOver(dialled, running).timeout(_limit);
    } catch (_) {
      if (running.isCompleted && !_stopWasSent) return;
      _endedBy = DatabaseProblem.stopFailed;
      close();
    } finally {
      dialled.then((socket) => socket.destroy()).ignore();
    }
  }

  Future<void> _killOver(Future<Socket> dialled, Completer<void> running) async {
    final other = await _signInOver(await dialled, _signIn, _limit);
    while (!running.isCompleted && isOpen) {
      _stopWasSent = true;
      await other.execute('KILL QUERY $_id');
      await Future.any([running.future, Future<void>.delayed(_untilNextStatementIsStopped)]);
    }
    other.close().ignore();
  }

  @override
  void close() {
    _connection.close().ignore();
    _socket.destroy();
    _ended();
  }

  @override
  Future<List<String>> databases() async => [
    for (final [name!] in await ask(
      'SELECT SCHEMA_NAME FROM information_schema.SCHEMATA '
      "ORDER BY SCHEMA_NAME IN ('information_schema', 'mysql', 'performance_schema', 'sys'), SCHEMA_NAME",
    ))
      name,
  ];

  @override
  Future<List<Relation>> relations() async => [
    for (final [name!, type!] in await ask('SHOW FULL TABLES'))
      if (type != 'SEQUENCE')
        (id: name, schema: _database, name: name, kind: type.contains('VIEW') ? RelationKind.view : RelationKind.table),
  ];

  @override
  Future<List<RelationColumn>> columnsOf(Relation relation) async => [
    for (final [name!, type!, isNullable!, key, ...] in await ask(
      'SHOW COLUMNS FROM ${quoted(relation.schema)}.${quoted(relation.name)}',
    ))
      (name: name, type: type, required: isNullable == 'NO', isKey: key == 'PRI'),
  ];

  static final _long = RegExp('char|text|blob|binary|json|geom|point|linestring|polygon');

  @override
  String startOfCell(RelationColumn column, String cell, int characters) =>
      _long.hasMatch(column.type) ? 'LEFT($cell, $characters)' : cell;

  @override
  String quoted(String name) => '`${name.replaceAll('`', '``')}`';
}
