import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/channel_socket.dart';
import 'package:tildeck/database/database_browser.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/postgres_connection.dart';

import 'test_secrets.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_POSTGRES_HOST'];

void main() {
  final skip = _host == null && _env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test PostgreSQL server' : null;

  group('a PostgreSQL server behind SSH', skip: skip, () {
    late SSHClient ssh;
    late PostgresConnection database;

    Future<PostgresConnection> open({
      String username = 'postgres',
      String? password,
      String database = 'postgres',
      int port = 5432,
      Dial? dialToStop,
    }) async {
      Future<Socket> dial() => dialThrough(ssh, _host!, port);
      return PostgresConnection.open(await dial(), dialToStop ?? dial, (
        username: username,
        password: password ?? _env['TILDECK_TEST_POSTGRES_PASSWORD']!,
        database: database,
      ));
    }

    Future<RunOutput> run(String sql, {RunLimits limits = const RunLimits()}) async {
      final output = RunOutput(limits: limits);
      await database.run(sql, output);
      return output;
    }

    Future<String?> value(String sql) async => (await run(sql)).tables.single.rows.single.single;

    Future<Relation> relation(String name) async =>
        (await database.relations()).singleWhere((relation) => relation.name == name);

    setUp(() async {
      if (_host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test PostgreSQL server was provided.');
      ssh = SSHClient(
        await SSHSocket.connect(_env['TILDECK_TEST_SSH_HOST']!, int.parse(_env['TILDECK_TEST_SSH_PORT'] ?? '2222')),
        username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
        onPasswordRequest: () => _env['TILDECK_TEST_SSH_PASSWORD'],
      );
      addTearDown(ssh.close);
      await ssh.authenticated;
      database = await open();
      addTearDown(database.close);
      await run('DROP SCHEMA IF EXISTS shop CASCADE; CREATE SCHEMA shop');
    });

    Matcher failsWith(DatabaseProblem problem, [String detail = '']) => throwsA(
      isA<DatabaseException>()
          .having((e) => e.problem, 'problem', problem)
          .having((e) => e.detail, 'detail', contains(detail)),
    );

    test('refuses a wrong password, an unknown database, and a closed port', () async {
      await expectLater(
        open(password: testSecret()),
        failsWith(DatabaseProblem.refused, 'password authentication failed'),
      );
      await expectLater(open(database: 'nowhere'), failsWith(DatabaseProblem.refused, 'does not exist'));
      await expectLater(open(port: 1), failsWith(DatabaseProblem.unreachable));
    });

    test('shows values as the server writes them, in its own time zone', () async {
      final output = await run(
        "SELECT 12345678901234567890.10::numeric AS n, '{\"a\":12345678901234567890}'::json, NULL, "
        "'{1,NULL}'::int[], true, '\\x00ff'::bytea, '2026-01-02 03:04:05+00'::timestamptz",
      );
      final table = output.tables.single;
      expect(table.columns.first, (name: 'n', isNumber: true));
      expect(table.rows.single, [
        '12345678901234567890.10',
        '{"a":12345678901234567890}',
        null,
        '{1,NULL}',
        't',
        r'\x00ff',
        '2026-01-02 03:04:05+00',
      ]);
      await run("ALTER ROLE postgres SET timezone = 'Asia/Jerusalem'");
      addTearDown(() => run('ALTER ROLE postgres RESET timezone'));
      final later = await open();
      final inZone = RunOutput();
      await later.run("SELECT '2026-01-02 03:04:05+00'::timestamptz", inZone);
      later.close();
      expect(inZone.tables.single.rows.single.single, '2026-01-02 05:04:05+02');
    });

    test('answers several statements in order, with messages, and stops at an error', () async {
      final output = await run(
        'CREATE TABLE shop.items (id int);\n'
        'INSERT INTO shop.items VALUES (1), (2);\n'
        "DO \$\$ BEGIN RAISE NOTICE 'look here'; END \$\$;\n"
        'SELECT id FROM shop.items ORDER BY id;\n'
        'SELECT missing FROM shop.items',
      );
      expect(output.parts.map((part) => part.runtimeType).toList(), [
        CommandDone,
        CommandDone,
        DatabaseMessage,
        CommandDone,
        ResultTable,
        DatabaseMessage,
      ]);
      expect((output.parts[1] as CommandDone).tag, 'INSERT 0 2');
      expect((output.parts[2] as DatabaseMessage).text, 'look here');
      expect(output.error!.text, contains('"missing" does not exist'));
      expect(output.error!.line, 5);
      expect(await value("SELECT to_regclass('shop.items')"), isNull);
    });

    test('keeps the first rows and changes all of them when a write returns more', () async {
      final output = await run(
        'CREATE TABLE shop.many (id int); INSERT INTO shop.many SELECT generate_series(1, 5000) RETURNING id',
      );
      final table = output.tables.single;
      expect((table.rows.length, table.total, table.isWhole), (1000, 5000, false));
      expect(await value('SELECT count(*) FROM shop.many'), '5000');
    });

    test('cuts a large cell, and keeps no more than its limit in all', () async {
      final cut = (await run("SELECT repeat('\u05d0', 1000000), 'small'")).tables.single;
      expect((cut.isCut(0, 0), cut.isCut(0, 1)), (true, false));
      expect(cut.rows.single.first, '\u05d0' * 50000);
      final large = await run(
        "SELECT repeat('x', 1000) FROM generate_series(1, 900)",
        limits: const RunLimits(bytes: 100 * 1000),
      );
      expect((large.tables.single.rows.length, large.tables.single.total), (100, 900));
    });

    test('stops a statement, long or late, and goes on with the same connection', () async {
      final process = await value('SELECT pg_backend_pid()');
      final sleeping = run('SELECT pg_sleep(60)');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await database.stop();
      expect((await sleeping).error!.text, contains('canceling statement'));
      final stopped = RunOutput();
      final endless = database.run(
        "SELECT repeat('x', 1000) FROM generate_series(1, 5000) a, generate_series(1, 10000) b",
        stopped,
      );
      while ((stopped.tables.firstOrNull?.total ?? 0) < 2000) {
        expect(stopped.error, isNull);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await database.stop();
      await endless;
      expect(stopped.error!.text, contains('canceling statement'));
      expect(stopped.tables.single.rows.length, 1000);
      for (var i = 0; i < 20; i++) {
        final short = run('SELECT $i');
        unawaited(database.stop());
        await short;
        expect(await value('SELECT pg_sleep(0.02)::text || $i'), '$i');
      }
      expect(await value('SELECT pg_backend_pid()'), process);
    });

    test('gives up a connection when it is not known whether a stop still arrives', () async {
      final listening = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(listening.close);
      final asked = listening.first;
      final unsure = await open(
        dialToStop: () async {
          final socket = await Socket.connect(listening.address, listening.port);
          return socket..done.ignore();
        },
      );
      final statement = expectLater(
        unsure.run('SELECT pg_sleep(0.5)', RunOutput()),
        failsWith(DatabaseProblem.stopFailed),
      );
      final stopping = unsure.stop();
      final stop = await asked;
      await Future<void>.delayed(const Duration(seconds: 1));
      stop
        ..setRawOption(RawSocketOption(RawSocketOption.levelSocket, 13, Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0])))
        ..destroy();
      await stopping;
      await statement;
      expect(unsure.isOpen, isFalse);
    });

    test('shows a limited account what it may read, and says what it may not', () async {
      final password = testSecret();
      await run(
        "DROP ROLE IF EXISTS reader; CREATE ROLE reader LOGIN PASSWORD '$password'; "
        'CREATE TABLE shop.open (id int); CREATE TABLE shop.shut (id int); '
        'GRANT USAGE ON SCHEMA shop TO reader; GRANT SELECT ON shop.open TO reader',
      );
      final reader = await open(username: 'reader', password: password);
      addTearDown(reader.close);
      Future<ResultTable> rows(String name) async {
        final table = (await reader.relations()).singleWhere((relation) => relation.name == name);
        return reader.rowsOf(table, await reader.columnsOf(table), offset: 0, count: 10);
      }

      expect((await rows('open')).total, 0);
      await expectLater(rows('shut'), failsWith(DatabaseProblem.refused, 'permission denied'));
      final change = RunOutput();
      await reader.run('DELETE FROM shop.open', change);
      expect(change.error!.text, contains('permission denied'));
    });

    test('knows an open transaction, and says it when the server ends the connection', () async {
      expect(database.inTransaction, isFalse);
      await run('BEGIN; CREATE TABLE shop.lost (id int)');
      expect(database.inTransaction, isTrue);
      final process = await value('SELECT pg_backend_pid()');
      final other = await open();
      addTearDown(other.close);
      final ended = database.closed;
      await other.run('SELECT pg_terminate_backend($process)', RunOutput());
      await ended.timeout(const Duration(seconds: 10));
      expect((database.isOpen, database.inTransaction), (false, false));
      await expectLater(run('SELECT 1'), failsWith(DatabaseProblem.cutOff));
    });

    test('ends with the SSH connection, also in the middle of a statement', () async {
      final sleeping = run('SELECT pg_sleep(60)');
      final ended = expectLater(sleeping, failsWith(DatabaseProblem.cutOff));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      ssh.close();
      await ended.timeout(const Duration(seconds: 10));
      expect(database.isOpen, isFalse);
      await expectLater(open(), failsWith(DatabaseProblem.disconnected));
    });

    test('says that COPY through the connection is not supported', () async {
      await expectLater(run('COPY (SELECT 1) TO STDOUT'), failsWith(DatabaseProblem.copyUnsupported));
    });

    test('lists databases, tables, and columns', () async {
      expect(await database.databases(), contains('postgres'));
      await run(
        'CREATE TABLE shop."Odd ""name""" (a int, "b c" varchar(20) NOT NULL, PRIMARY KEY ("b c", a)); '
        'CREATE VIEW shop.seen AS SELECT 1 AS one; '
        'CREATE TABLE shop.parts (day date) PARTITION BY RANGE (day); '
        "CREATE TABLE shop.parts_old PARTITION OF shop.parts FOR VALUES FROM ('2020-01-01') TO ('2021-01-01')",
      );
      final relations = await database.relations();
      expect(
        relations.where((relation) => relation.schema == 'shop').map((relation) => (relation.name, relation.kind)),
        [('Odd "name"', RelationKind.table), ('parts', RelationKind.table), ('seen', RelationKind.view)],
      );
      expect(await database.columnsOf(await relation('Odd "name"')), [
        (name: 'a', type: 'integer', required: true, isKey: true),
        (name: 'b c', type: 'character varying(20)', required: true, isKey: true),
      ]);
    });

    test('shows the rows of a table sorted, filtered, and in pages', () async {
      await run(
        'CREATE TABLE shop.orders (id int PRIMARY KEY, "in" int, note text); '
        "INSERT INTO shop.orders SELECT i, i % 10, CASE WHEN i = 3 THEN repeat('\u05d0', 20000) END FROM generate_series(1, 25) i",
      );
      final orders = await relation('orders');
      final columns = await database.columnsOf(orders);
      Future<ResultTable> rows({String filter = '', RowOrder? order, int offset = 0, int count = 10}) =>
          database.rowsOf(orders, columns, filter: filter, order: order, offset: offset, count: count);
      Iterable<String?> ids(ResultTable table) => table.rows.map((row) => row.first);

      final first = await rows();
      expect(ids(first), [for (var i = 1; i <= 10; i++) '$i']);
      expect((first.rows[2].last!.length, first.isCut(2, 2), first.isCut(1, 2)), (10000, true, false));
      expect(ids(await rows(offset: 20)), ['21', '22', '23', '24', '25']);
      expect(ids(await rows(order: (column: 'id', descending: true), count: 2)), ['25', '24']);
      expect(ids(await rows(order: (column: 'in', descending: true), count: 3)), ['9', '19', '8']);
      expect(ids(await rows(filter: '"in" = 5 -- by the last digit')), ['5', '15', '25']);
      await expectLater(rows(filter: 'nothing = 1'), failsWith(DatabaseProblem.refused, 'does not exist'));
      expect(ids(await rows(count: 1)), ['1']);
    });

    test('shows a full page of a wide table with large cells', () async {
      final names = [for (var i = 0; i < 100; i++) 'c$i'];
      await run(
        'CREATE TABLE shop.wide (id int PRIMARY KEY, ${names.map((name) => '$name text').join(', ')}); '
        "INSERT INTO shop.wide SELECT i, ${names.map((_) => "repeat('\u05d0', 2000)").join(', ')} FROM generate_series(1, 201) i",
      );
      final wide = await relation('wide');
      final page = await database.rowsOf(wide, await database.columnsOf(wide), offset: 0, count: 201);
      expect((page.rows.length, page.rows.last.first, page.isCut(200, 100)), (201, '201', true));
    });

    test('a table that is chosen again shows its new columns and keeps the filter', () async {
      await run(
        'CREATE TABLE shop.growing (id int PRIMARY KEY, old int); INSERT INTO shop.growing VALUES (1, 1), (2, 2)',
      );
      final browser = DatabaseBrowser(open);
      addTearDown(browser.dispose);
      final growing = await relation('growing');
      await browser.show(growing);
      await browser.filter('id = 2');
      await run('ALTER TABLE shop.growing DROP COLUMN old; ALTER TABLE shop.growing ADD COLUMN fresh int');
      await browser.show(growing);
      expect(browser.problem, isNull);
      expect(browser.shown!.columns.map((column) => column.name), ['id', 'fresh']);
      expect(browser.shown!.rows.rows, [
        ['2', null],
      ]);
    });

    test('sorts by the key alone, without the columns that its index only includes', () async {
      await run(
        "CREATE TABLE shop.included (id int, doc json, PRIMARY KEY (id) INCLUDE (doc)); INSERT INTO shop.included VALUES (2, '{}'), (1, '{}')",
      );
      final included = await relation('included');
      final columns = await database.columnsOf(included);
      expect(columns.map((column) => column.isKey), [true, false]);
      final page = await database.rowsOf(included, columns, offset: 0, count: 10);
      expect(page.rows.map((row) => row.first), ['1', '2']);
    });
  });
}
