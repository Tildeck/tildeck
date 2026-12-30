import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/channel_socket.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/mssql_connection.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck_mssql/tildeck_mssql.dart';

import 'test_secrets.dart';

final _env = Platform.environment;
final _hebrew = lookupAppLocalizations(const Locale('he')).tablesTitle;
final _digits = List.generate(10, (digit) => 'SELECT $digit AS d').join(' UNION ALL ');

class _Unanswered extends ChannelSocket {
  _Unanswered(super.channel, this._isSilenced);

  final bool Function(List<int> data) _isSilenced;

  @override
  void add(List<int> data) {
    if (!_isSilenced(data)) super.add(data);
  }
}

class _EndsWithTheAnswer extends ChannelSocket {
  _EndsWithTheAnswer(super.channel, this._question);

  final int _question;
  var _isAsked = false;

  @override
  void add(List<int> data) {
    _isAsked |= data.first == _question;
    super.add(data);
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => super.listen(
    (data) {
      onData!(data);
      if (!_isAsked) return;
      sleep(const Duration(milliseconds: 300));
      onDone!();
    },
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}

void main() {
  final host = _env['TILDECK_TEST_MSSQL_HOST'];
  final skip = host == null && _env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SQL Server' : null;
  group('a SQL Server behind SSH', skip: skip, () => _behindSsh(host));
}

void _behindSsh(String? host) {
  late SSHClient ssh;
  late MssqlConnection database;

  Future<MssqlConnection> open({
    String username = 'sa',
    String? password,
    String database = 'master',
    int port = 1433,
    ChannelSocket? through,
    Duration limit = const Duration(seconds: 15),
  }) async => MssqlConnection.open(through ?? await dialThrough(ssh, host!, port), (
    username: username,
    password: password ?? _env['TILDECK_TEST_DATABASE_PASSWORD']!,
    database: database,
  ), limit: limit);

  Future<RunOutput> run(String sql, {RunLimits limits = const RunLimits(), MssqlConnection? on}) async {
    final output = RunOutput(limits: limits);
    await (on ?? database).run(sql, output);
    return output;
  }

  Future<void> make(String sql) async => expect((await run(sql)).error?.text, isNull);

  Future<List<String?>> row(String sql) async {
    final output = await run(sql);
    expect(output.error?.text, isNull);
    return output.tables.last.rows.single;
  }

  Future<String?> value(String sql) async => (await row(sql)).single;

  Future<Relation> relation(String name) async =>
      (await database.relations()).singleWhere((relation) => relation.name == name);

  Matcher failsWith(DatabaseProblem problem, [String detail = '']) => throwsA(
    isA<DatabaseException>()
        .having((e) => e.problem, 'problem', problem)
        .having((e) => e.detail, 'detail', contains(detail)),
  );

  setUp(() async {
    if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but the test SQL Server is missing.');
    ssh = SSHClient(
      await SSHSocket.connect(_env['TILDECK_TEST_SSH_HOST']!, int.parse(_env['TILDECK_TEST_SSH_PORT'] ?? '2222')),
      username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
      onPasswordRequest: () => _env['TILDECK_TEST_SSH_PASSWORD'],
    );
    addTearDown(ssh.close);
    await ssh.authenticated;
    final admin = await open();
    final made = await run(
      "IF DB_ID('shop') IS NOT NULL BEGIN ALTER DATABASE shop SET SINGLE_USER WITH ROLLBACK IMMEDIATE; "
      'DROP DATABASE shop END; CREATE DATABASE shop',
      on: admin,
    );
    admin.close();
    expect(made.error?.text, isNull);
    database = await open(database: 'shop');
    addTearDown(database.close);
  });

  test('refuses a wrong password, an unknown database, and a closed port', () async {
    await expectLater(
      open(password: 'a;b=c&${testSecret()}'),
      failsWith(DatabaseProblem.refused, "Login failed for user 'sa'"),
    );
    await expectLater(open(database: 'nowhere'), failsWith(DatabaseProblem.refused, 'nowhere'));
    await expectLater(open(database: 'shop\x00_test'), failsWith(DatabaseProblem.refused, 'shop'));
    await expectLater(open(username: ''), failsWith(DatabaseProblem.cutOff, 'username'));
    await expectLater(open(port: 1), failsWith(DatabaseProblem.unreachable));
  });

  test('signs in with any character in the name and the password', () async {
    final password = 'Aa1;&=%@:/?#}{\\" \'${testSecret()}';
    await make("CREATE LOGIN [odd;name@x/y] WITH PASSWORD = '${password.replaceAll("'", "''")}'");
    addTearDown(() => run('DROP LOGIN [odd;name@x/y]'));
    final odd = await open(username: 'odd;name@x/y', password: password);
    addTearDown(odd.close);
    expect((await run('SELECT SUSER_SNAME()', on: odd)).tables.single.rows.single.single, 'odd;name@x/y');
  });

  test('shows values as the server writes them', () async {
    final asServerWrites = {
      "CAST(-12345678901234567890.10 AS decimal(38,2))": 'varchar(50)',
      'CAST(0.05 AS decimal(5,2))': 'varchar(50)',
      'CAST(-9223372036854775808 AS bigint)': 'varchar(50)',
      'CAST(255 AS tinyint)': 'varchar(50)',
      'CAST(1 AS bit)': 'varchar(50)',
      'CAST(0 AS bit)': 'varchar(50)',
      "CAST('6F9619FF-8B86-D011-B42D-00C04FC964FF' AS uniqueidentifier)": 'varchar(50)',
      "CAST('2026-01-02' AS date)": 'varchar(50), {}, 23',
      "CAST('0001-01-01' AS date)": 'varchar(50), {}, 23',
      "CAST('13:14:15.1234567' AS time)": 'varchar(50)',
      "CAST('13:14:15' AS time(0))": 'varchar(50)',
      "CAST('2026-01-02 13:14:15.997' AS datetime)": 'varchar(50), {}, 121',
      "CAST('2026-01-02 13:14:15.003' AS datetime)": 'varchar(50), {}, 121',
      "CAST('1753-01-01 00:00:00.007' AS datetime)": 'varchar(50), {}, 121',
      "CAST('2026-01-02 13:14:00' AS smalldatetime)": 'varchar(50), {}, 120',
      "CAST('2026-01-02 13:14:15.1230000' AS datetime2)": 'varchar(50), {}, 121',
      "CAST('2026-01-02 13:14:15.12' AS datetime2(2))": 'varchar(50), {}, 121',
      "CAST('2026-01-02 13:14:15.1234567 -07:30' AS datetimeoffset)": 'varchar(50), {}, 121',
      "CAST('2026-07-02 13:14:15 +03:00' AS datetimeoffset(0))": 'varchar(50), {}, 121',
      "CAST('<a><b>1</b></a>' AS xml)": 'nvarchar(max)',
      "N'$_hebrew'": 'nvarchar(50)',
      "CAST(N'$_hebrew' COLLATE Hebrew_CI_AS AS varchar(50))": 'nvarchar(50)',
      "CAST('ab' AS char(5))": 'varchar(50)',
      "CAST('text' AS text)": 'varchar(50)',
      '0xDEADBEEF': 'varchar(50), {}, 1',
      'CAST(0x AS varbinary(9))': 'varchar(50), {}, 1',
      "CAST('/1/2/' AS hierarchyid)": 'varchar(50), CAST({} AS varbinary(99)), 1',
    };
    final shown = await row(
      'SELECT ${[for (final (i, each) in asServerWrites.keys.indexed) '$each AS c$i'].join(', ')}',
    );
    final written = await row(
      'SELECT ${[for (final (i, MapEntry(key: each, value: how)) in asServerWrites.entries.indexed) 'CONVERT(${how.contains('{}') ? how.replaceAll('{}', each) : '$how, $each'}) AS c$i'].join(', ')}',
    );
    expect(shown, written);
  });

  test('shows money, fractions, and variants, and knows which columns are numbers', () async {
    final output = await run(
      "SELECT CAST(922337203685477.5807 AS money) money, CAST(-0.5 AS smallmoney) small, CAST(1234567.5 AS float) f, "
      'CAST(0.1 AS real) r, CAST(1e20 AS float) big, CAST(1e-9 AS float) tiny, CAST(0 AS float) zero, NULL nothing, '
      "'' empty, CAST(CAST(1.50 AS decimal(5,2)) AS sql_variant) v, CAST(0xFF AS sql_variant) bytes, "
      "CAST(CAST('2026-01-02' AS date) AS sql_variant) day, "
      "CAST(CAST('2026-01-02 13:14:15 +03:00' AS datetimeoffset) AS sql_variant) moment, "
      "CAST(CAST('2026-01-02 13:14:15 +00:00' AS datetimeoffset) AS sql_variant) moment_utc",
    );
    expect(output.tables.single.rows.single, [
      '922337203685477.5807',
      '-0.5000',
      '1234567.5',
      '0.1',
      '1E+20',
      '1E-09',
      '0',
      null,
      '',
      '1.50',
      '0xFF',
      '2026-01-02 00:00:00',
      '2026-01-02 13:14:15 +03:00',
      '2026-01-02 13:14:15 +00:00',
    ]);
    expect(output.tables.single.columns.where((column) => column.isNumber).map((column) => column.name), [
      'money',
      'small',
      'f',
      'r',
      'big',
      'tiny',
      'zero',
      'nothing',
    ]);
  });

  test('answers several statements in order, with the messages between them', () async {
    final output = await run(
      'CREATE TABLE items (id int);\n'
      "INSERT INTO items VALUES (1), (2); PRINT N'$_hebrew';\n"
      'UPDATE items SET id = 3 WHERE id = 2;\n'
      'SELECT id FROM items ORDER BY id;\n'
      'SELECT 1/0 AS impossible;\n'
      'SELECT 5 AS five; DELETE FROM items WHERE id = 9;\n',
    );
    expect(output.parts.map((part) => part.runtimeType).toList(), [
      CommandDone,
      DatabaseMessage,
      CommandDone,
      ResultTable,
      ResultTable,
      DatabaseMessage,
      ResultTable,
      CommandDone,
    ]);
    expect(output.parts.whereType<CommandDone>().map((part) => part.affected), [2, 1, 0]);
    expect((output.parts[1] as DatabaseMessage).text, _hebrew);
    expect(output.error!.text, allOf(startsWith('Msg 8134, Level 16, State 1, Line 5\n'), contains('zero')));
    expect(output.tables.map((table) => table.rows.map((row) => row.single)), [
      ['1', '3'],
      <String>[],
      ['5'],
    ]);
  });

  test('never runs only the first part of a text', () async {
    await make('CREATE TABLE precious (id int); INSERT INTO precious VALUES (1), (2)');
    await run('DELETE FROM precious \x00 WHERE id = 1');
    expect(await value('SELECT count(*) FROM precious WHERE id = 2'), '1');
  });

  test('tells that a statement without a result is done, and what is wrong with one', () async {
    final done = (await run('CREATE TABLE quiet (id int)')).parts.single as CommandDone;
    expect((done.tag, done.affected), ('', null));
    final wrong = await run('SELEC 1');
    expect(wrong.parts.single, wrong.error);
    expect(wrong.error!.text, startsWith('Msg '));
    await make("CREATE PROCEDURE broken AS THROW 50001, 'not today', 1");
    expect((await run('EXEC broken')).error!.text, 'Msg 50001, Level 16, State 1, Procedure broken, Line 1\nnot today');
  });

  test('goes on when the server sends many messages with a result', () async {
    const tables = 30;
    await make([for (var i = 0; i < tables; i++) 'CREATE TABLE t$i (id int); INSERT INTO t$i VALUES ($i)'].join('; '));
    final output = await run(
      'SET STATISTICS IO ON; SELECT * FROM ${[for (var i = 0; i < tables; i++) 't$i'].join(' CROSS JOIN ')}',
    ).timeout(const Duration(seconds: 10));
    expect(output.tables.single.rows.single, [for (var i = 0; i < tables; i++) '$i']);
    expect(output.parts.whereType<DatabaseMessage>(), isNotEmpty);
    final printed = await run(
      'DECLARE @i int = 0; WHILE @i < 3000 BEGIN PRINT @i; SET @i += 1 END; SELECT 1 AS one',
    ).timeout(const Duration(seconds: 10));
    expect(printed.tables.single.rows.single, ['1']);
  });

  test('keeps the first rows of a long result, cuts a large cell, and keeps no more than its limit', () async {
    await make(
      'SELECT * INTO d FROM ($_digits) x; SELECT a.d INTO many FROM d a CROSS JOIN d b CROSS JOIN d c CROSS JOIN d e',
    );
    final many = (await run('SELECT * FROM many')).tables.single;
    expect((many.rows.length, many.total, many.isWhole), (1000, 10000, false));
    final cut = (await run(
      "SELECT REPLICATE(CAST(N'${_hebrew[0]}' AS nvarchar(max)), 1000000), 'small', "
      'CAST(REPLICATE(CAST(0x00 AS varbinary(max)), 1000000) AS varbinary(max))',
    )).tables.single;
    expect([for (var column = 0; column < 3; column++) cut.isCut(0, column)], [true, false, true]);
    expect(cut.rows.single.first, _hebrew[0] * 50000);
    final large = await run("SELECT REPLICATE('x', 1000) FROM many", limits: const RunLimits(bytes: 100 * 1000));
    expect((large.tables.single.rows.length, large.tables.single.total), (100, 10000));
  });

  test('takes no more than its limit out of the driver', () async {
    final client = MssqlClient(
      await dialThrough(ssh, host!, 1433),
      username: 'sa',
      password: _env['TILDECK_TEST_DATABASE_PASSWORD']!,
      database: 'master',
    );
    addTearDown(client.close);
    await client.opened;
    var (bytes, total, messages) = (0, 0, 0);
    await client.run(
      "DECLARE @told int = 0; WHILE @told < 50 BEGIN PRINT 'again' SET @told += 1 END; "
      "SELECT TOP 50 REPLICATE('x', 1000), REPLICATE('y', 1000), NULL FROM sys.all_objects",
      rows: 1000,
      messages: 10,
      bytes: 9500,
      bytesInCell: 1000,
      onEvent: (event) => switch (event) {
        MssqlRow(:final cells) => bytes += cells.fold(0, (sum, cell) => sum + (cell?.length ?? 0)),
        MssqlRowCount(total: final seen) => total = seen,
        MssqlMessage() => messages++,
        _ => null,
      },
    );
    const oneMoreToShowTheCut = 1;
    expect((bytes, total, messages), (9500 + oneMoreToShowTheCut, 50, 10));
    for (final (line, mostTold) in [('INSERT INTO #told VALUES (1)', 10), ('INSERT INTO #told VALUES (NULL)', 11)]) {
      var told = 0;
      await client.run(
        'CREATE TABLE #told (id int NOT NULL); DECLARE @told int = 0; '
        'WHILE @told < 50 BEGIN $line SET @told += 1 END; DROP TABLE #told',
        rows: 1000,
        messages: 10,
        bytes: 1000,
        bytesInCell: 1000,
        onEvent: (_) => told++,
      );
      expect(told, mostTold, reason: line);
    }
  });

  test('stops a statement, long or late, and goes on with the same connection', () async {
    await make('SELECT * INTO d FROM ($_digits) x; CREATE TABLE #own (id int); CREATE TABLE after_long (id int)');
    final process = await value('SELECT @@SPID');
    final long = run("WAITFOR DELAY '00:01:00'; INSERT INTO after_long VALUES (1)");
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await database.stop().timeout(const Duration(seconds: 2));
    expect((await long).error, isA<StatementStopped>());
    expect(await value('SELECT count(*) FROM after_long'), '0');
    final stopped = RunOutput();
    final endless = database.run(
      "SELECT REPLICATE('x', 1000) FROM d a, d b, d c, d e, d f, d g, d h, d i, d j",
      stopped,
    );
    while ((stopped.tables.firstOrNull?.total ?? 0) < 2000) {
      expect(stopped.error, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await database.stop();
    await endless;
    expect(stopped.error, isA<StatementStopped>());
    expect(stopped.tables.single.rows.length, 1000);
    for (var i = 0; i < 20; i++) {
      final short = run("WAITFOR DELAY '00:00:00.${'${i * 2}'.padLeft(3, '0')}'");
      unawaited(database.stop());
      await short;
      expect(await value("WAITFOR DELAY '00:00:00.020'; SELECT $i AS i"), '$i');
    }
    expect(await row('SELECT @@SPID, count(*) FROM #own'), [process, '0']);
  });

  test('an open transaction outlives a statement that was stopped', () async {
    await make('CREATE TABLE kept (id int); BEGIN TRANSACTION; INSERT INTO kept VALUES (1)');
    final long = run("WAITFOR DELAY '00:01:00'");
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await database.stop();
    await long;
    await database.currentDatabase();
    expect(database.inTransaction, isTrue);
    await make('COMMIT');
    await database.currentDatabase();
    expect((database.inTransaction, await value('SELECT count(*) FROM kept')), (false, '1'));
  });

  test('stops a statement that only sends messages', () async {
    for (var i = 0; i < 10; i++) {
      final chatty = run("WHILE 1 = 1 BEGIN PRINT 'again' WAITFOR DELAY '00:00:00.001' END");
      await Future<void>.delayed(Duration(milliseconds: 20 + i));
      await database.stop();
      expect((await chatty).error, isA<StatementStopped>());
    }
  });

  test('gives up a connection when its statement can not be stopped', () async {
    const attention = 6;
    final deaf = await open(
      through: _Unanswered(await ssh.forwardLocal(host!, 1433), (data) => data.first == attention),
    );
    final output = RunOutput();
    final statement = expectLater(
      deaf.run("SELECT 1 AS one; WAITFOR DELAY '00:01:00'", output),
      failsWith(DatabaseProblem.stopFailed),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await deaf.stop().timeout(const Duration(seconds: 10));
    await statement.timeout(const Duration(seconds: 1));
    expect(deaf.isOpen, isFalse);
    expect(output.error, isNull);
  });

  test('says one thing when the connection drops before a statement has stopped', () async {
    const attention = 6;
    final channel = await ssh.forwardLocal(host!, 1433);
    final dropped = await open(
      through: _Unanswered(channel, (data) {
        if (data.first != attention) return false;
        ssh.close();
        return true;
      }),
    );
    final output = RunOutput();
    final statement = expectLater(
      dropped.run("SELECT 1 AS one; WAITFOR DELAY '00:01:00'", output),
      failsWith(DatabaseProblem.stopFailed),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await dropped.stop();
    await statement;
    expect(output.error, isNull);
  });

  test('waits no longer than its limit for an answer to a question of its own', () async {
    const limit = Duration(seconds: 1);
    const longest = Duration(seconds: 2);
    await expectLater(
      open(through: _Unanswered(await ssh.forwardLocal(host!, 1433), (_) => true), limit: limit).timeout(longest),
      failsWith(DatabaseProblem.timeout),
    );
    final silent = await open(
      through: _Unanswered(
        await ssh.forwardLocal(host, 1433),
        (data) => latin1.decode(data).replaceAll('\x00', '').contains('TRANCOUNT'),
      ),
      limit: limit,
    );
    await expectLater(silent.currentDatabase().timeout(longest), failsWith(DatabaseProblem.timeout));
  });

  test('knows which database its statements run in, and an open transaction', () async {
    await make('CREATE DATABASE archive');
    addTearDown(() async {
      final admin = await open();
      await run('ALTER DATABASE archive SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE archive', on: admin);
      admin.close();
    });
    Future<(String?, bool)> state() async => (await database.currentDatabase(), database.inTransaction);
    expect(await state(), ('shop', false));
    await run('BEGIN TRANSACTION');
    expect((await run('SELECT 1/0')).error, isNotNull);
    expect(await state(), ('shop', true));
    expect((await run('USE nowhere')).error, isNotNull);
    expect(await state(), ('shop', false));
    await run("EXEC('USE archive'); SELECT 1");
    expect(await state(), ('shop', false));
    await run('USE archive; SELECT missing');
    expect(await state(), ('shop', false));
    await run('USE archive');
    expect(await state(), ('archive', false));
    for (final (aside, mayBeInTransaction) in [
      ('SHOWPLAN_ALL', false),
      ('STATISTICS XML', false),
      ('NOEXEC', true),
      ('FMTONLY', true),
    ]) {
      await run('SET $aside ON');
      expect(await state(), ('archive', mayBeInTransaction), reason: aside);
      await run('SET $aside OFF');
      expect(await state(), ('archive', false), reason: aside);
    }
    await run('BEGIN TRANSACTION; SET NOEXEC ON');
    expect(await state(), ('archive', true));
    await run('SET NOEXEC OFF');
    await run('ROLLBACK');
    await run('SET ROWCOUNT 1; USE shop');
    expect(await state(), ('shop', false));
  });

  test('shows a limited account what it may read, and says what it may not', () async {
    final password = 'Aa1${testSecret()}';
    await make('CREATE TYPE phone FROM nvarchar(20)');
    await make(
      "CREATE LOGIN reader WITH PASSWORD = '$password'; CREATE USER reader FOR LOGIN reader; "
      'CREATE TABLE open_one (id int, number phone); CREATE TABLE shut (id int); GRANT SELECT ON open_one TO reader',
    );
    addTearDown(() => run('DROP USER reader; DROP LOGIN reader'));
    final reader = await open(username: 'reader', password: password, database: 'shop');
    addTearDown(reader.close);
    expect(await reader.databases(), containsAll(['shop', 'master']));
    final seen = (await reader.relations()).single;
    expect(seen.name, 'open_one');
    expect((await reader.columnsOf(seen)).map((column) => column.type), ['int', 'nvarchar(20)']);
    expect((await reader.rowsOf(seen, await reader.columnsOf(seen), offset: 0, count: 10)).total, 0);
    expect((await run('DELETE FROM open_one', on: reader)).error!.text, contains('denied'));
    reader.close();
  });

  test('notices when the server or SSH ends the connection', () async {
    final process = await value('SELECT @@SPID');
    final other = await open();
    addTearDown(other.close);
    final ended = database.closed;
    await run('KILL $process', on: other);
    await ended.timeout(const Duration(seconds: 10));
    expect((database.isOpen, database.inTransaction), (false, false));
    await expectLater(run('SELECT 1'), failsWith(DatabaseProblem.cutOff));

    final cut = expectLater(run("WAITFOR DELAY '00:01:00'", on: other), failsWith(DatabaseProblem.cutOff));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    ssh.close();
    await cut.timeout(const Duration(seconds: 10));
    expect(other.isOpen, isFalse);
  });

  test('notices a connection that ends together with an answer', () async {
    const login = 0x10, batch = 0x01;
    await expectLater(
      open(through: _EndsWithTheAnswer(await ssh.forwardLocal(host!, 1433), login)),
      failsWith(DatabaseProblem.cutOff),
    );
    final other = await open(through: _EndsWithTheAnswer(await ssh.forwardLocal(host, 1433), batch));
    await expectLater(run('SELECT 1', on: other), failsWith(DatabaseProblem.cutOff));
    expect(other.isOpen, isFalse);
  });

  test('a connection that is closed during a statement ends it', () async {
    final long = expectLater(run("WAITFOR DELAY '00:01:00'"), failsWith(DatabaseProblem.cutOff));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    database
      ..close()
      ..close();
    await long.timeout(const Duration(seconds: 1));
  });

  test('lists databases, tables, and columns', () async {
    final databases = await database.databases();
    expect(databases.indexOf('shop') < databases.indexOf('master'), isTrue);
    await make('CREATE SCHEMA [my schema]');
    await make('CREATE TYPE short FROM nvarchar(7); CREATE TYPE charge FROM decimal(10,2)');
    await make(
      'CREATE TABLE [my schema].[Odd ]]name] ([a] int NOT NULL, [b ]]c] nvarchar(20) NOT NULL, d decimal(9,2), '
      'e varchar(max), f datetime2(3), g varbinary(16), h short, i text, j charge, PRIMARY KEY ([b ]]c], a))',
    );
    await make('CREATE VIEW seen AS SELECT 1 AS one');
    expect((await database.relations()).map((relation) => (relation.schema, relation.name, relation.kind)), [
      ('dbo', 'seen', RelationKind.view),
      ('my schema', 'Odd ]name', RelationKind.table),
    ]);
    final odd = await relation('Odd ]name');
    final columns = await database.columnsOf(odd);
    expect(columns.map((column) => (column.name, column.type, column.required, column.isKey)), [
      ('a', 'int', true, true),
      ('b ]c', 'nvarchar(20)', true, true),
      ('d', 'decimal(9,2)', false, false),
      ('e', 'varchar(max)', false, false),
      ('f', 'datetime2(3)', false, false),
      ('g', 'varbinary(16)', false, false),
      ('h', 'nvarchar(7)', false, false),
      ('i', 'text', false, false),
      ('j', 'decimal(10,2)', false, false),
    ]);
    await make("INSERT INTO [my schema].[Odd ]]name] (a, [b ]]c], i, j) VALUES (1, 'x', 'long', 2.5)");
    final rows = await database.rowsOf(odd, columns, offset: 0, count: 5);
    expect(rows.rows.single, ['1', 'x', null, null, null, null, null, 'long', '2.50']);
  });

  test('shows the rows of a table sorted, filtered, and in pages', () async {
    await make(
      'CREATE TABLE orders (id int PRIMARY KEY, [in] int, note nvarchar(max), photo varbinary(max), doc xml, '
      'place geometry); INSERT INTO orders (id, [in]) VALUES '
      '${[for (var i = 1; i <= 25; i++) '($i, ${i % 10})'].join(', ')}; '
      "UPDATE orders SET note = REPLICATE(CAST(N'${_hebrew[0]}' AS nvarchar(max)), 20000), "
      "photo = CAST(REPLICATE(CAST('x' AS varchar(max)), 20000) AS varbinary(max)), doc = '<a>1</a>', "
      'place = geometry::Point(1, 2, 0) WHERE id = 3',
    );
    final orders = await relation('orders');
    final columns = await database.columnsOf(orders);
    Future<ResultTable> rows({String filter = '', RowOrder? order, int offset = 0, int count = 10}) =>
        database.rowsOf(orders, columns, filter: filter, order: order, offset: offset, count: count);
    Iterable<String?> ids(ResultTable table) => table.rows.map((row) => row.first);

    final first = await rows();
    expect(ids(first), [for (var i = 1; i <= 10; i++) '$i']);
    final [_, _, note, photo, doc, place] = first.rows[2];
    expect((note, first.isCut(2, 2), first.isCut(1, 2)), (_hebrew[0] * 10000, true, false));
    expect((photo!.length, photo.startsWith('0x7878'), first.isCut(2, 3)), (10000, true, true));
    expect((doc, place!.startsWith('0x')), ('<a>1</a>', true));
    expect(ids(await rows(offset: 20)), ['21', '22', '23', '24', '25']);
    expect(ids(await rows(order: (column: 'id', descending: true), count: 2)), ['25', '24']);
    expect(ids(await rows(order: (column: 'in', descending: true), count: 3)), ['9', '19', '8']);
    expect(ids(await rows(filter: '[in] = 5 -- by the last digit')), ['5', '15', '25']);
    await expectLater(rows(filter: 'nothing = 1'), failsWith(DatabaseProblem.refused, 'nothing'));
    await make('SELECT TOP 5 id INTO no_key FROM orders ORDER BY id');
    final keyless = await relation('no_key');
    final all = await database.rowsOf(keyless, await database.columnsOf(keyless), offset: 0, count: 10);
    expect(all.total, 5);
  });
}
