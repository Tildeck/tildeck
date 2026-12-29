import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/channel_socket.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/mysql_connection.dart';

import 'test_secrets.dart';

final _env = Platform.environment;

void main() {
  for (final brand in ['MYSQL', 'MARIADB']) {
    final host = _env['TILDECK_TEST_${brand}_HOST'];
    final skip = host == null && _env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test $brand server' : null;
    group('a $brand server behind SSH', skip: skip, () => _behindSsh(host));
  }
}

final _digits = List.generate(10, (digit) => 'SELECT $digit AS d').join(' UNION ALL ');

void _behindSsh(String? host) {
  late SSHClient ssh;
  late MysqlConnection database;

  Future<MysqlConnection> open({
    String username = 'root',
    String? password,
    String database = 'mysql',
    int port = 3306,
    Dial? dialToStop,
  }) async {
    Future<ChannelSocket> dial() => dialThrough(ssh, host!, port);
    return MysqlConnection.open(await dial(), dialToStop ?? dial, (
      username: username,
      password: password ?? _env['TILDECK_TEST_DATABASE_PASSWORD']!,
      database: database,
    ));
  }

  Future<RunOutput> run(String sql, {RunLimits limits = const RunLimits()}) async {
    final output = RunOutput(limits: limits);
    await database.run(sql, output);
    return output;
  }

  Future<String?> value(String sql) async {
    final output = await run(sql);
    expect(output.error?.text, isNull);
    return output.tables.single.rows.single.single;
  }

  Future<Relation> relation(String name) async =>
      (await database.relations()).singleWhere((relation) => relation.name == name);

  setUp(() async {
    if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but a test database server is missing.');
    ssh = SSHClient(
      await SSHSocket.connect(_env['TILDECK_TEST_SSH_HOST']!, int.parse(_env['TILDECK_TEST_SSH_PORT'] ?? '2222')),
      username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
      onPasswordRequest: () => _env['TILDECK_TEST_SSH_PASSWORD'],
    );
    addTearDown(ssh.close);
    await ssh.authenticated;
    final admin = await open();
    final made = RunOutput();
    await admin.run('DROP DATABASE IF EXISTS shop; CREATE DATABASE shop CHARACTER SET utf8mb4', made);
    admin.close();
    expect(made.error?.text, isNull);
    database = await open(database: 'shop');
    addTearDown(database.close);
  });

  Matcher failsWith(DatabaseProblem problem, [String detail = '']) => throwsA(
    isA<DatabaseException>()
        .having((e) => e.problem, 'problem', problem)
        .having((e) => e.detail, 'detail', contains(detail)),
  );

  test('refuses a wrong password, an unknown database, and a closed port', () async {
    await expectLater(open(password: testSecret()), failsWith(DatabaseProblem.refused, 'Access denied'));
    await expectLater(open(database: 'nowhere'), failsWith(DatabaseProblem.refused, 'Unknown database'));
    await expectLater(open(port: 1), failsWith(DatabaseProblem.unreachable));
  });

  test('shows values as the server writes them, and bytes as hexadecimal', () async {
    await run('CREATE TABLE raw (id binary(4), small varbinary(9), body blob, flag bit(1), doc json, day date)');
    final output = await run(
      "INSERT INTO raw VALUES (x'DEADBEEF', '', x'00FF', b'1', '{\"a\": 12345678901234567890}', '2026-01-02');"
      "SELECT 12345678901234567890.10 AS n, '\u05e9\u05dc\u05d5\u05dd', NULL, '', raw.* FROM raw",
    );
    expect(output.error?.text, isNull);
    final table = output.tables.single;
    expect(table.columns.first, (name: 'n', isNumber: true));
    expect(table.columns.map((column) => column.isNumber).skip(1), everyElement(isFalse));
    expect(table.rows.single, [
      '12345678901234567890.10',
      '\u05e9\u05dc\u05d5\u05dd',
      null,
      '',
      '0xDEADBEEF',
      '0x',
      '0x00FF',
      '0x01',
      '{"a": 12345678901234567890}',
      '2026-01-02',
    ]);
  });

  test('compares a variable with a column, as the server does by itself', () async {
    await run("CREATE TABLE names (name varchar(20)); INSERT INTO names VALUES ('Dana')");
    expect((await run("SET @wanted = 'dana'")).error?.text, isNull);
    expect(await value('SELECT name FROM names WHERE name = @wanted'), 'Dana');
  });

  test('answers several statements in order, and stops at an error', () async {
    final output = await run(
      'CREATE TABLE items (id int);\n'
      'INSERT INTO items VALUES (1), (2);\n'
      'UPDATE items SET id = 3 WHERE id = 2;\n'
      'SELECT id FROM items ORDER BY id;\n'
      'SELECT 5;\n'
      'SELECT missing FROM items;\n'
      'DELETE FROM items',
    );
    expect(output.parts.map((part) => part.runtimeType).toList(), [
      CommandDone,
      CommandDone,
      CommandDone,
      ResultTable,
      ResultTable,
      DatabaseMessage,
    ]);
    final done = output.parts.whereType<CommandDone>().toList();
    expect(done.map((part) => part.affected), [0, 2, 1]);
    expect(done[1].tag, startsWith('Records: 2'));
    expect(done[2].tag, startsWith('Rows matched: 1'));
    expect(output.tables.map((table) => table.rows), [
      [
        ['1'],
        ['3'],
      ],
      [
        ['5'],
      ],
    ]);
    expect(output.error!.text, allOf(startsWith('Error 1054:'), contains("'missing'")));
    expect(await value('SELECT count(*) FROM items'), '2');
  });

  test('tells the warnings of the server', () async {
    final output = await run("SELECT CAST('12 apples' AS SIGNED)");
    expect(output.tables.single.rows.single, ['12']);
    final warning = output.parts.whereType<DatabaseMessage>().single;
    expect(warning.isError, isFalse);
    expect(warning.text, allOf(startsWith('Warning 1292:'), contains('12 apples')));
  });

  test('shows the results of a procedure', () async {
    expect((await run('CREATE PROCEDURE both_of() BEGIN SELECT 1; SELECT 2; END')).error?.text, isNull);
    final output = await run('CALL both_of()');
    expect(output.tables.map((table) => table.rows.single.single), ['1', '2']);
  });

  test('keeps the first rows of a long result, cuts a large cell, and keeps no more than its limit', () async {
    await run('CREATE TABLE d AS $_digits; CREATE TABLE many AS SELECT a.d FROM d a, d b, d c, d e');
    final many = (await run('SELECT * FROM many')).tables.single;
    expect((many.rows.length, many.total, many.isWhole), (1000, 10000, false));
    final cut = (await run("SELECT repeat('\u05d0', 1000000), 'small', repeat(x'00', 1000000)")).tables.single;
    expect([for (var column = 0; column < 3; column++) cut.isCut(0, column)], [true, false, true]);
    expect(cut.rows.single.first, '\u05d0' * 50000);
    final large = await run("SELECT repeat('x', 1000) FROM many", limits: const RunLimits(bytes: 100 * 1000));
    expect((large.tables.single.rows.length, large.tables.single.total), (100, 10000));
  });

  test('reads a cell that is longer than one packet', () async {
    final admin = await open();
    addTearDown(admin.close);
    await admin.run('SET GLOBAL max_allowed_packet = 67108864', RunOutput());
    final large = await open();
    addTearDown(large.close);
    final output = RunOutput();
    await large.run("SELECT repeat('x', 20000000), 'after'; SELECT 7", output);
    expect(output.error?.text, isNull);
    expect(output.tables.first.rows.single.first!.length, 100 * 1000);
    expect(output.tables.first.rows.single.last, 'after');
    expect(output.tables.last.rows.single, ['7']);
  });

  test('stops a statement, long or late, and goes on with the same connection', () async {
    final process = await value('SELECT connection_id()');
    await run('CREATE TABLE d AS $_digits; CREATE TABLE after_long (id int)');
    const manyRows = 'FROM d a, d b, d c, d e, d f, d g, d h, d i';
    final long = run('SELECT sum(sqrt(a.d) * sha1(i.d)) $manyRows, d j, d k; INSERT INTO after_long VALUES (1)');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await database.stop();
    expect((await long).error!.text, contains('interrupted'));
    expect(await value('SELECT count(*) FROM after_long'), '0');
    final sleepers = run('SELECT sleep(60); SELECT sleep(60); SELECT sleep(60)');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await database.stop();
    await sleepers.timeout(const Duration(seconds: 1));
    final stopped = RunOutput();
    final endless = database.run("SELECT repeat('x', 1000) $manyRows", stopped);
    while ((stopped.tables.firstOrNull?.total ?? 0) < 2000) {
      expect(stopped.error?.text, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await database.stop();
    await endless;
    expect(stopped.error!.text, contains('interrupted'));
    expect(stopped.tables.single.rows.length, 1000);
    for (var i = 0; i < 20; i++) {
      final short = run('SELECT sleep(${i * 0.002})');
      unawaited(database.stop());
      await short;
      expect(await value('SELECT concat(sleep(0.02), $i)'), '0$i');
    }
    expect(await value('SELECT connection_id()'), process);
  });

  test('gives up a connection when its statement can not be stopped', () async {
    final alone = await open(dialToStop: () => dialThrough(ssh, host!, 1));
    final statement = expectLater(alone.run('SELECT sleep(60)', RunOutput()), failsWith(DatabaseProblem.stopFailed));
    await alone.stop();
    await statement;
    expect(alone.isOpen, isFalse);
  });

  test('shows a limited account what it may read, and says what it may not', () async {
    final password = testSecret();
    await run(
      "DROP USER IF EXISTS reader; CREATE USER reader IDENTIFIED BY '$password'; "
      'CREATE TABLE open_one (id int); CREATE TABLE shut (id int); GRANT SELECT ON shop.open_one TO reader',
    );
    final reader = await open(username: 'reader', password: password, database: 'shop');
    addTearDown(reader.close);
    expect(await reader.databases(), isNot(contains('mysql')));
    final seen = (await reader.relations()).single;
    expect(seen.name, 'open_one');
    expect((await reader.rowsOf(seen, await reader.columnsOf(seen), offset: 0, count: 10)).total, 0);
    final change = RunOutput();
    await reader.run('DELETE FROM open_one', change);
    expect(change.error!.text, contains('denied'));
  });

  test('says that a way to sign in is not supported', () async {
    final isMaria = (await value('SELECT version()'))!.contains('MariaDB');
    final method = isMaria ? 'ed25519' : 'sha256_password';
    final password = testSecret();
    if (isMaria) await run("INSTALL SONAME 'auth_ed25519'");
    final made = await run(
      "DROP USER IF EXISTS other; CREATE USER other IDENTIFIED ${isMaria ? "VIA $method USING PASSWORD('$password')" : "WITH $method BY '$password'"}",
    );
    expect(made.error?.text, isNull);
    await expectLater(
      open(username: 'other', password: password),
      failsWith(DatabaseProblem.signInUnsupported, method),
    );
  });

  test('knows an open transaction, also after an error', () async {
    await run('CREATE TABLE kept (id int PRIMARY KEY) ENGINE=InnoDB; INSERT INTO kept VALUES (1)');
    expect(database.inTransaction, isFalse);
    await run('START TRANSACTION; INSERT INTO kept VALUES (2)');
    expect(database.inTransaction, isTrue);
    expect((await run('INSERT INTO kept VALUES (2)')).error, isNotNull);
    expect(database.inTransaction, isTrue);
    await run('ROLLBACK');
    expect(database.inTransaction, isFalse);
    expect(await value('SELECT count(*) FROM kept'), '1');
  });

  test('notices when the server or SSH ends the connection', () async {
    final process = await value('SELECT connection_id()');
    final other = await open();
    addTearDown(other.close);
    final ended = database.closed;
    await other.run('KILL $process', RunOutput());
    await ended.timeout(const Duration(seconds: 10));
    expect((database.isOpen, database.inTransaction), (false, false));
    await expectLater(run('SELECT 1'), failsWith(DatabaseProblem.cutOff));

    final cut = expectLater(other.run('SELECT sleep(60)', RunOutput()), failsWith(DatabaseProblem.cutOff));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    ssh.close();
    await cut.timeout(const Duration(seconds: 10));
    expect(other.isOpen, isFalse);
  });

  test('lists databases, tables, and columns', () async {
    final databases = await database.databases();
    expect(databases.indexOf('shop') < databases.indexOf('mysql'), isTrue);
    await run(
      'CREATE TABLE `Odd ``name``` (a int, `b c` varchar(20) NOT NULL, PRIMARY KEY (`b c`, a)); '
      'CREATE VIEW seen AS SELECT 1 AS one',
    );
    expect((await database.relations()).map((relation) => (relation.schema, relation.name, relation.kind)), [
      ('shop', 'Odd `name`', RelationKind.table),
      ('shop', 'seen', RelationKind.view),
    ]);
    final columns = await database.columnsOf(await relation('Odd `name`'));
    expect(columns.map((column) => (column.name, column.required, column.isKey)), [
      ('a', true, true),
      ('b c', true, true),
    ]);
    expect(columns.last.type, 'varchar(20)');
  });

  test('shows the rows of a table sorted, filtered, and in pages', () async {
    await run(
      'CREATE TABLE orders (id int PRIMARY KEY, `in` int, note text, photo longblob, doc json, place point); '
      'INSERT INTO orders (id, `in`) VALUES ${[for (var i = 1; i <= 25; i++) '($i, ${i % 10})'].join(', ')}; '
      "UPDATE orders SET note = repeat('\u05d0', 20000), photo = repeat(x'FF', 20000), doc = '[1]', "
      'place = point(1, 2) WHERE id = 3',
    );
    final orders = await relation('orders');
    final columns = await database.columnsOf(orders);
    Future<ResultTable> rows({String filter = '', RowOrder? order, int offset = 0, int count = 10}) =>
        database.rowsOf(orders, columns, filter: filter, order: order, offset: offset, count: count);
    Iterable<String?> ids(ResultTable table) => table.rows.map((row) => row.first);

    final first = await rows();
    expect(ids(first), [for (var i = 1; i <= 10; i++) '$i']);
    final [_, _, note, photo, doc, place] = first.rows[2];
    expect((note, first.isCut(2, 2), first.isCut(1, 2)), ('\u05d0' * 10000, true, false));
    expect((photo!.length, photo.startsWith('0xFFFF'), first.isCut(2, 3)), (10000, true, true));
    expect((doc, place!.startsWith('0x')), ('[1]', true));
    expect(ids(await rows(offset: 20)), ['21', '22', '23', '24', '25']);
    expect(ids(await rows(order: (column: 'id', descending: true), count: 2)), ['25', '24']);
    expect(ids(await rows(order: (column: 'in', descending: true), count: 3)), ['9', '19', '8']);
    expect(ids(await rows(filter: '`in` = 5 -- by the last digit')), ['5', '15', '25']);
    await expectLater(rows(filter: 'nothing = 1'), failsWith(DatabaseProblem.refused, 'nothing'));
  });
}
