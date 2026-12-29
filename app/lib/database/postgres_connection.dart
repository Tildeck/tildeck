import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:async/async.dart' show StreamSinkTransformer;
import 'package:postgres/messages.dart';
import 'package:postgres/postgres.dart';
import 'package:stream_channel/stream_channel.dart';

import 'database_connection.dart';

class PostgresConnection extends DatabaseConnection {
  PostgresConnection._(this._dial, this._wire, this._connection);

  final Dial _dial;
  final _Wire _wire;
  final Connection _connection;

  static const _signInLimit = Duration(seconds: 15);
  static const _stopLimit = Duration(seconds: 10);

  static Future<PostgresConnection> open(Socket dialled, Dial dial, DatabaseSignIn signIn) async {
    final wire = _Wire(signIn);
    Socket? socket = dialled;
    try {
      final connection = await IOOverrides.runZoned(
        () => Connection.open(
          Endpoint(
            host: _neverResolved,
            database: signIn.database,
            username: signIn.username,
            password: signIn.password,
          ),
          settings: ConnectionSettings(
            sslMode: SslMode.disable,
            connectTimeout: _signInLimit,
            queryMode: QueryMode.simple,
            transformer: wire,
          ),
        ),
        socketConnect: (host, port, {sourceAddress, sourcePort = 0, timeout}) async {
          final unused = socket!;
          socket = null;
          return unused;
        },
      );
      return PostgresConnection._(dial, wire, connection);
    } on ServerException catch (e) {
      throw DatabaseException(DatabaseProblem.refused, e.message);
    } on TimeoutException {
      throw const DatabaseException(DatabaseProblem.timeout);
    } on PgException catch (e) {
      throw DatabaseException(DatabaseProblem.cutOff, e.message);
    } finally {
      socket?.destroy();
    }
  }

  static const _neverResolved = 'none.invalid';

  Completer<void>? _running;
  Future<void>? _stopping;

  @override
  Future<void> get closed => _connection.closed;

  @override
  bool get isOpen => _connection.isOpen;

  @override
  bool get isRunning => _running != null;

  @override
  bool get inTransaction => isOpen && _connection.transactionStatus != TransactionStatus.idle;

  @override
  Future<void> run(String sql, RunOutput output) async {
    if (isRunning) throw StateError('a statement is still running');
    final running = _running = Completer<void>();
    _wire.listen(output, sql);
    try {
      await _connection.executeAll(sql);
    } on PgException catch (e) {
      if (isOpen && output.error == null) output.message(DatabaseMessage(e.message, isError: true));
    } finally {
      running.complete();
      await _stopping;
      _wire.listen(null, '');
      _stopping = null;
      _running = null;
    }
    if (!isOpen) {
      throw DatabaseException(_wire.sawCopy ? DatabaseProblem.copyUnsupported : _endedBy ?? DatabaseProblem.cutOff);
    }
  }

  DatabaseProblem? _endedBy;

  @override
  Future<void> stop() async {
    final running = _running;
    if (running == null) return;
    await (_stopping ??= _stop(running));
  }

  Future<void> _stop(Completer<void> running) async {
    Socket? socket;
    var isSent = false;
    try {
      socket = await _dial();
      if (!running.isCompleted) {
        isSent = true;
        socket.add(_wire.cancelRequest());
        await socket.drain<void>().timeout(_stopLimit);
      }
      await running.future.timeout(_stopLimit);
    } catch (_) {
      if (running.isCompleted && !isSent) return;
      _endedBy = DatabaseProblem.stopFailed;
      close();
    } finally {
      socket?.destroy();
    }
  }

  @override
  void close() => _connection.close(force: true).ignore();

  Future<List<List<String?>>> _ask(String sql) async {
    final output = RunOutput(limits: const RunLimits(rows: 50000));
    await run(sql, output);
    if (output.error case final error?) throw DatabaseException(DatabaseProblem.refused, error.text);
    return output.tables.single.rows;
  }

  @override
  Future<List<String>> databases() async => [
    for (final [name!] in await _ask(
      'SELECT datname FROM pg_catalog.pg_database '
      "WHERE datallowconn AND NOT datistemplate AND has_database_privilege(oid, 'CONNECT') ORDER BY 1",
    ))
      name,
  ];

  @override
  Future<List<Relation>> relations() async => [
    for (final [id!, schema!, name!, kind!] in await _ask(
      'SELECT c.oid, n.nspname, c.relname, c.relkind '
      'FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace '
      "WHERE c.relkind IN ('r', 'p', 'f', 'v', 'm') AND NOT c.relispartition "
      "AND n.nspname <> 'information_schema' AND n.nspname !~ '^pg_' "
      'ORDER BY n.nspname, c.relname',
    ))
      (
        id: id,
        schema: schema,
        name: name,
        kind: const {'v', 'm'}.contains(kind) ? RelationKind.view : RelationKind.table,
      ),
  ];

  @override
  Future<List<RelationColumn>> columnsOf(Relation relation) async => [
    for (final [name!, type!, required!, isKey!] in await _ask(
      'SELECT a.attname, pg_catalog.format_type(a.atttypid, a.atttypmod), a.attnotnull, '
      'EXISTS (SELECT FROM pg_catalog.pg_constraint k '
      "WHERE k.conrelid = a.attrelid AND k.contype = 'p' AND a.attnum = ANY (k.conkey)) "
      'FROM pg_catalog.pg_attribute a '
      'WHERE a.attrelid = ${int.parse(relation.id)} AND a.attnum > 0 AND NOT a.attisdropped '
      'ORDER BY a.attnum',
    ))
      (name: name, type: type, required: required == 't', isKey: isKey == 't'),
  ];

  static const _mostCharactersInBrowsedCell = 10000;
  static const _mostCharactersInBrowsedPage = 16 * 1000 * 1000;
  static const _mostBytesInCharacter = 4;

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
      for (final RelationColumn(:name) in columns)
        'left(t.${_quoted(name)}::text, ${mostInCell + 1}) AS ${_quoted(name)}',
    ];
    final sorted = [
      if (order != null) 't.${_quoted(order.column)}${order.descending ? ' DESC' : ''}',
      for (final column in columns)
        if (column.isKey && column.name != order?.column) 't.${_quoted(column.name)}',
    ];
    final output = RunOutput(
      limits: RunLimits(rows: count, bytes: cells * (mostInCell + 1) * _mostBytesInCharacter),
    );
    await run(
      [
        'SELECT ${shown.join(', ')}',
        'FROM ${_quoted(relation.schema)}.${_quoted(relation.name)} AS t',
        if (filter.trim().isNotEmpty) 'WHERE (\n$filter\n)',
        if (sorted.isNotEmpty) 'ORDER BY ${sorted.join(', ')}',
        'LIMIT $count OFFSET $offset',
      ].join('\n'),
      output,
    );
    if (output.error case final error?) throw DatabaseException(DatabaseProblem.refused, error.text);
    final table = output.tables.single;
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

  static String _quoted(String name) => '"${name.replaceAll('"', '""')}"';
}

class _Wire implements StreamChannelTransformer<Message, Message> {
  _Wire(this._signIn);

  final DatabaseSignIn _signIn;
  BackendKeyMessage? _key;
  RunOutput? _output;
  var _sql = '';
  bool sawCopy = false;

  static const _copyIn = 0x47;
  static const _copyOut = 0x48;

  void listen(RunOutput? output, String sql) {
    _output = output;
    _sql = sql;
  }

  @override
  StreamChannel<Message> bind(StreamChannel<Message> channel) => channel
      .changeStream((messages) => messages.where(_heard))
      .transformSink(
        StreamSinkTransformer.fromHandlers(
          handleData: (message, sink) => sink.add(message is StartupMessage ? _Startup(_signIn) : message),
        ),
      );

  bool _heard(Message message) {
    final output = _output;
    switch (message) {
      case BackendKeyMessage():
        _key = message;
      case UnknownMessage(code: _copyIn || _copyOut):
        sawCopy = true;
      case RowDescriptionMessage(:final fieldDescriptions):
        output?.startTable([
          for (final field in fieldDescriptions) (name: field.fieldName, isNumber: _numbers.contains(field.typeOid)),
        ]);
      case DataRowMessage(:final values):
        output?.row(values);
        return false;
      case CommandCompleteMessage(:final tag):
        output?.finish(tag);
      case ErrorOrNoticeMessage():
        output?.message(_messageOf(message));
      default:
    }
    return true;
  }

  static const _numbers = {20, 21, 23, 26, 700, 701, 790, 1700};

  DatabaseMessage _messageOf(ErrorOrNoticeMessage message) {
    String field(int id) => message.fields.where((field) => field.id == id).firstOrNull?.text ?? '';
    final position = int.tryParse(field(ErrorFieldId.position));
    return DatabaseMessage(
      field(ErrorFieldId.message),
      detail: field(ErrorFieldId.detail),
      hint: field(ErrorFieldId.hint),
      isError: message is ErrorResponseMessage,
      line: position == null ? null : '\n'.allMatches(String.fromCharCodes(_sql.runes.take(position - 1))).length + 1,
    );
  }

  List<int> cancelRequest() =>
      CancelRequestMessage(processId: _key!.processId, secretKey: _key!.secretKey).asBytes(encoding: utf8);
}

class _Startup extends ClientMessage {
  const _Startup(this._signIn);

  final DatabaseSignIn _signIn;

  static const _protocol = 3 << 16;

  @override
  void applyToBuffer(PgByteDataWriter buffer) {
    final words = [
      for (final word in [
        'user',
        _signIn.username,
        'database',
        _signIn.database,
        'client_encoding',
        'UTF8',
        'application_name',
        'Tildeck',
      ])
        buffer.encodeString(word),
    ];
    buffer
      ..writeInt32(words.fold(4 + 4 + 1, (length, word) => length + word.bytesLength + 1))
      ..writeInt32(_protocol);
    words.forEach(buffer.writeEncodedString);
    buffer.writeInt8(0);
  }
}
