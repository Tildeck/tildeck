import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tildeck/database/server_databases.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/databases_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'shell_harness.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_SSH_HOST'];
final _databaseHost = _env['TILDECK_TEST_POSTGRES_HOST'];

void main() {
  final skip = _databaseHost == null && _env['TILDECK_REQUIRE_SSH_TESTS'] == null;

  Iterable<TerminalSession> sessions(WidgetTester tester) =>
      tester.widgetList<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false)).map((panel) => panel.session);

  ServerDatabases databasesIn(WidgetTester tester) =>
      tester.widget<DatabasesPage>(find.byType(DatabasesPage, skipOffstage: false)).databases;

  Future<void> tellDocker(Shell shell, SSHClient client) async {
    final answer =
        'variable ${jsonEncode('POSTGRES_PASSWORD=${_env['TILDECK_TEST_DATABASE_PASSWORD']}')}\n'
        'address $_databaseHost\nnetwork shop_default\n';
    var isTold = false;
    Future<void> tell() async {
      final session = await client.execute('set -- \$SSH_CONNECTION; umask 077; cat > "/tmp/docker-\$2-db"');
      session.stdin.add(utf8.encode(answer));
      await session.stdin.close();
      await session.done;
      isTold = true;
    }

    unawaited(tell());
    await shell.until(() => isTold, 'the container');
  }

  Future<Shell> connect(WidgetTester tester, {Size size = const Size(1280, 900), bool keyBar = false}) async {
    if (_databaseHost == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test PostgreSQL server was provided.');
    final shell = await Shell.start(
      tester,
      size: size,
      keyBar: keyBar,
      connector: SshConnector(knownHosts: MemoryKnownHosts()),
      hosts: [
        HostEntry(
          id: 'server',
          name: 'Web 01',
          host: _host!,
          port: int.tryParse(_env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222,
          username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
          password: _env['TILDECK_TEST_SSH_PASSWORD'],
          os: HostOs.alpine,
        ),
      ],
    );
    await shell.tap('host-server');
    await shell.until(() => shell.shows('trustHostKey'), 'the question about the server');
    await shell.tap('trustHostKey');
    await shell.until(() => sessions(tester).first.state == SessionState.connected, 'the terminal');
    await tellDocker(shell, sessions(tester).first.client!);
    return shell;
  }

  Future<void> query(WidgetTester tester, Shell shell, String sql) async {
    final open = databasesIn(tester).open!;
    await shell.tap('showQuery');
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text = sql;
    await shell.tap('runQuery');
    await shell.until(() => !open.editor.running, 'the end of the statement');
  }

  Future<void> leave(WidgetTester tester, Shell shell) async {
    final clients = [
      for (final session in sessions(tester)) session.client,
      for (final page in tester.widgetList<DatabasesPage>(find.byType(DatabasesPage, skipOffstage: false)))
        page.databases.link.current,
    ].nonNulls;
    await tester.pumpWidget(const SizedBox());
    await shell.until(() => clients.every((client) => client.isClosed), 'the connections to close');
    await shell.settle();
  }

  testWidgets('the databases open from the terminal, on its connection, and outlive it', (tester) async {
    final shell = await connect(tester);
    final terminal = sessions(tester).single;
    final client = terminal.client!;
    await tester.tap(shell.key('tab-0'), buttons: kSecondaryMouseButton);
    await shell.settle();
    await shell.tap('tabDatabases');
    await shell.until(() => shell.shows('container-db'), 'the container');
    await shell.tap('container-db');
    await shell.until(() => shell.shows('connectDatabase'), 'the form');
    await shell.tap('connectDatabase');
    await shell.until(() => databasesIn(tester).open?.browser.relations != null, 'the tables');
    expect(databasesIn(tester).link.current, same(client));
    expect(find.textContaining('postgres · Web 01'), findsWidgets);
    expect(shell.vault.databasesOn('server').single.container, 'db');

    await query(tester, shell, "CREATE TEMP TABLE kept AS SELECT 'still here' AS text; SELECT * FROM kept");
    expect(find.text('still here'), findsOneWidget);

    await shell.lock();
    await shell.unlock();
    await query(tester, shell, 'SELECT text FROM kept');
    expect(find.text('still here'), findsOneWidget, reason: 'the lock leaves open connections as they are');

    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    if (find.byType(AlertDialog).evaluate().isNotEmpty) {
      await tester.tap(find.widgetWithText(FilledButton, 'Close'));
      await shell.settle();
    }
    expect(sessions(tester), isEmpty);
    expect(client.isClosed, isFalse, reason: 'the database still uses it');
    await query(tester, shell, 'SELECT text FROM kept');
    expect(find.text('still here'), findsOneWidget);

    client.close();
    await shell.until(() => shell.shows('databaseAgain'), 'the drop');
    await shell.tap('databaseAgain');
    await shell.until(() => databasesIn(tester).link.current != null, 'a connection to the server');
    await tellDocker(shell, databasesIn(tester).link.current!);
    final editor = databasesIn(tester).open!.editor;
    await shell.until(() => !editor.running, 'the answer about the container');
    if (!editor.isConnected) await shell.tap('databaseAgain');
    await shell.until(() => editor.isConnected, 'a connection of its own');
    expect(databasesIn(tester).link.current, isNot(same(client)));

    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    expect(find.byType(DatabasesPage), findsNothing);
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('the button beside a container opens its database', (tester) async {
    final shell = await connect(tester);
    await shell.until(() => shell.shows('usageSummary'), 'the numbers');
    await shell.tap('usageSummary');
    await tester.tap(find.text('Containers'));
    await shell.until(() => shell.shows('containerDatabase-db'), 'the container');
    expect(shell.shows('containerDatabase-web'), isFalse);
    await shell.tap('containerDatabase-db');
    await shell.until(() => shell.shows('connectDatabase'), 'the form');
    await shell.tap('connectDatabase');
    await shell.until(() => databasesIn(tester).open?.browser.relations != null, 'the tables');
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('an open transaction is not closed without asking', (tester) async {
    final shell = await connect(tester);
    await tester.tap(shell.key('tab-0'), buttons: kSecondaryMouseButton);
    await shell.settle();
    await shell.tap('tabDatabases');
    await shell.until(() => shell.shows('container-db'), 'the container');
    await shell.tap('container-db');
    await shell.until(() => shell.shows('connectDatabase'), 'the form');
    await shell.tap('connectDatabase');
    await shell.until(() => databasesIn(tester).open?.browser.relations != null, 'the tables');
    await query(tester, shell, 'BEGIN');
    await shell.tap('allDatabases');
    await tester.tap(find.text('Cancel'));
    await shell.settle();
    expect(databasesIn(tester).open, isNotNull);
    await shell.tap('allDatabases');
    await shell.tap('confirmCloseDatabase');
    expect(databasesIn(tester).open, isNull);
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('on a phone going back leaves one step at a time', (tester) async {
    final shell = await connect(tester, size: const Size(412, 915), keyBar: true);
    await shell.tap('sessionMenu');
    await shell.tap('tabDatabases');
    await shell.until(() => shell.shows('container-db'), 'the container');
    await shell.tap('container-db');
    await shell.until(() => shell.shows('connectDatabase'), 'the form');
    await shell.tap('connectDatabase');
    await shell.until(() => databasesIn(tester).open?.browser.relations != null, 'the tables');
    await query(tester, shell, 'SELECT 7 AS seven');
    await shell.back();
    expect(shell.shows('filterTables'), isTrue);
    await shell.back();
    await shell.until(() => shell.shows('container-db'), 'the list');
    await shell.back();
    expect(find.byType(DatabasesPage), findsNothing);
    await leave(tester, shell);
  }, skip: skip);
}
