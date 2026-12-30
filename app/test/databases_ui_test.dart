import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/docker_databases.dart';
import 'package:tildeck/database/server_databases.dart';
import 'package:tildeck/ui/database_texts.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'databases_support.dart';
import 'fake_database.dart';
import 'test_secrets.dart';
import 'waits.dart';

const _phone = Size(400, 860);

void main() {
  Future<String?> copiedBy(WidgetTester tester, Future<void> Function() act) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await act();
    return copied;
  }

  Future<void> settledOnce(WidgetTester tester, bool Function() done, String what) async {
    await tester.until(done, what);
    await tester.pumpAndSettle();
  }

  Future<PersonalVault> openVault(WidgetTester tester) async {
    late PersonalVault vault;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('databases');
      addTearDown(() => dir.delete(recursive: true));
      vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await vault.load();
      await vault.create(testSecret());
      await vault.put(const HostEntry(id: 'web', name: 'Web', host: 'web.test', username: 'ops'));
    });
    return vault;
  }

  Finder shownText(String name, String text) => find.descendant(of: key(name), matching: find.text(text));

  testWidgets('a table is browsed: pages, order, and a filter', (tester) async {
    final shown = ShownDatabases(tester);
    await shown.show();
    await shown.open();
    await shown.tap('relation-public.customers');
    final asked = shown.server.open.last.asked;
    expect(find.textContaining('1 - 200'), findsOneWidget);

    await shown.tap('nextPage');
    expect((asked.last.offset, find.textContaining('201 - 400').evaluate().length), (200, 1));
    await shown.tap('nextPage');
    expect(tester.widget<IconButton>(key('nextPage')).onPressed, isNull, reason: 'the last page');

    await shown.tap('column-3');
    expect((asked.last.order, asked.last.offset), ((column: 'total', descending: false), 0));
    await shown.tap('column-3');
    expect(asked.last.order, (column: 'total', descending: true));
    await shown.tap('column-3');
    expect(asked.last.order, isNull);

    await tester.enterText(key('rowFilter'), "city = 'Haifa'");
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(asked.last.filter, "city = 'Haifa'");
    await shown.tap('relation-public.customers');
    expect(asked.last.filter, "city = 'Haifa'", reason: 'the filter is still in the box');

    await tester.enterText(key('rowFilter'), 'nothing = 1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.textContaining('column does not exist'), findsOneWidget);
    expect(key('cell-0-0'), findsOneWidget, reason: 'the rows that were there stay');
    await shown.tap('databaseAgain');
    expect(asked.last.filter, 'nothing = 1');
    await tester.tap(key('refreshTables'));
    await tester.pumpAndSettle();
    expect(find.textContaining('column does not exist'), findsOneWidget, reason: 'the rows still do not match the box');

    await shown.tap('relation-public.orders');
    expect((asked.last.relation, asked.last.filter), (orders, ''));
    expect(tester.widget<TextField>(key('rowFilter')).controller!.text, isEmpty);
  });

  testWidgets('without a primary key the first rows are shown, with the reason', (tester) async {
    final shown = ShownDatabases(tester)..server.onOpen = (database) => database.hasKey = false;
    await shown.show();
    await shown.open();
    await shown.tap('relation-public.customers');
    expect(find.textContaining('Without a primary key'), findsOneWidget);
    expect(tester.widget<IconButton>(key('nextPage')).onPressed, isNull);
    await shown.tap('showColumns');
    expect(shownText('columnOf-id', 'integer  ·  NOT NULL'), findsOneWidget);
  });

  testWidgets('tables are filtered by name and by schema', (tester) async {
    final shown = ShownDatabases(tester);
    await shown.show();
    await shown.open();
    await tester.enterText(key('filterTables'), 'reports');
    await tester.pumpAndSettle();
    expect(key('relation-reports.recent_orders'), findsOneWidget);
    expect(key('relation-public.orders'), findsNothing);
  });

  testWidgets('a cell shows its whole value and copies what the server sent', (tester) async {
    final shown = ShownDatabases(tester);
    shown.server.onOpen = (database) => database.answer = (output) {
      output
        ..startTable([(name: 'note', isNumber: false), (name: 'more', isNumber: false)])
        ..finish('SELECT 1');
      output.tables.single
        ..rows.add(['first\nsecond\u202e', null])
        ..total = 1;
    };
    await shown.show();
    await shown.open();
    await shown.type('SELECT 1');
    await shown.tap('runQuery');
    expect(shownText('cell-0-0', 'first\u21b5second\ufffd'), findsOneWidget);
    expect(shownText('cell-0-1', 'NULL'), findsOneWidget);

    await shown.tap('cell-0-0');
    expect(tester.widget<SelectableText>(key('wholeValue')).data, 'first\nsecond\u202e');
    expect(await copiedBy(tester, () => shown.tap('copyWholeValue')), 'first\nsecond\u202e');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.longPress(key('cell-0-0'));
    await tester.pumpAndSettle();
    expect(await copiedBy(tester, () => shown.tap('copyRow')), '"first\nsecond\u202e"\t');
    expect(await copiedBy(tester, () => shown.tap('copyResult')), 'note\tmore\n"first\nsecond\u202e"\t');
  });

  testWidgets('results that are not whole say so', (tester) async {
    final shown = ShownDatabases(tester);
    shown.server.onOpen = (database) => database.answer = (output) {
      output.startTable([(name: 'n', isNumber: true)]);
      for (var i = 0; i < 5000; i++) {
        output.row([Uint8List.fromList('$i'.codeUnits)]);
      }
      output.finish('SELECT 5000');
    };
    await shown.show();
    await shown.open();
    await shown.type('SELECT n FROM numbers');
    await shown.tap('runQuery');
    expect(find.text('First 1000 of 5000 rows'), findsOneWidget);
  });

  testWidgets('an error shows its line, and each result has its place', (tester) async {
    final shown = ShownDatabases(tester);
    shown.server.onOpen = (database) => database.answer = (output) {
      output
        ..startTable([(name: 'a', isNumber: false)])
        ..finish('SELECT 0')
        ..finish('INSERT 0 3')
        ..message(const DatabaseMessage('syntax error at or near "FORM"', isError: true, line: 3));
    };
    await shown.show();
    await shown.open();
    await shown.type('SELECT 1');
    await shown.tap('runQuery');
    expect(find.text('Line 3'), findsOneWidget);
    expect(find.text('INSERT 0 3'), findsOneWidget);
    await tester.tap(find.text('Result 1'));
    await tester.pumpAndSettle();
    expect(key('column-0'), findsOneWidget);
  });

  testWidgets('a value that is open stays itself when another result arrives', (tester) async {
    final shown = ShownDatabases(tester);
    final gate = Completer<void>();
    late RunOutput running;
    void answer(RunOutput output, String value) => output
      ..startTable([(name: 'a', isNumber: false)])
      ..row([Uint8List.fromList(value.codeUnits)])
      ..finish('SELECT 1');
    shown.server.onOpen = (database) => database
      ..gate = gate
      ..answer = (output) => answer(running = output, 'first');
    await shown.show();
    await shown.open();
    await shown.type('SELECT 1');
    await shown.tap('runQuery');
    await shown.tap('cell-0-0');
    answer(running, 'second');
    gate.complete();
    await tester.pumpAndSettle();
    expect(await copiedBy(tester, () => shown.tap('copyWholeValue')), 'first');
  });

  testWidgets('an error that comes after a result was chosen is shown in its place', (tester) async {
    final shown = ShownDatabases(tester);
    final gate = Completer<void>();
    late RunOutput running;
    shown.server.onOpen = (database) => database
      ..gate = gate
      ..answer = (output) => running = output
        ..startTable([(name: 'a', isNumber: false)])
        ..finish('SELECT 0')
        ..startTable([(name: 'b', isNumber: false)])
        ..finish('SELECT 0');
    await shown.show();
    await shown.open();
    await shown.type('SELECT 1');
    await shown.tap('runQuery');
    await tester.tap(find.text('Result 1'));
    await tester.pumpAndSettle();
    expect(find.text('a'), findsOneWidget);
    running.message(const DatabaseMessage('division by zero', isError: true));
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('division by zero'), findsOneWidget);
    await tester.tap(find.text('Result 1'));
    await tester.pumpAndSettle();
    expect(find.text('a'), findsOneWidget);
  });

  testWidgets('after a drop nothing runs until the user connects again', (tester) async {
    final shown = ShownDatabases(tester);
    await shown.show();
    await shown.open();
    await shown.type('BEGIN');
    shown.server.onOpen = (database) => database.inTransaction = true;
    await shown.tap('runQuery');
    expect(find.text('Transaction open'), findsOneWidget);
    shown.server.open.last.close();
    await tester.pumpAndSettle();
    expect(find.textContaining('The open transaction was cancelled.'), findsOneWidget);
    expect(tester.widget<FilledButton>(key('runQuery')).onPressed, isNull);
    await shown.tap('databaseAgain');
    expect(tester.widget<FilledButton>(key('runQuery')).onPressed, isNotNull);
  });

  testWidgets(
    'on a phone the list, a table, and the query are separate steps',
    (tester) async {
      final shown = ShownDatabases(tester);
      await shown.show(size: _phone, locale: 'he');
      await shown.open();
      await shown.tap('relation-public.customers');
      expect(key('rowFilter'), findsOneWidget);
      expect(key('filterTables'), findsNothing);
      await shown.tap('backToTables');
      await shown.tap('showQuery');
      expect(key('sqlText'), findsOneWidget);
      expect(await shown.page.currentState!.stepBack(), isTrue);
      await tester.pumpAndSettle();
      expect(key('filterTables'), findsOneWidget);
      expect(await shown.page.currentState!.stepBack(), isTrue);
      await tester.pumpAndSettle();
      expect(key('container-shop-db-1'), findsOneWidget);
      expect(await shown.page.currentState!.stepBack(), isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('leaving a database asks first, and another one can be chosen', (tester) async {
    final shown = ShownDatabases(tester)..mayClose = false;
    await shown.show();
    await shown.open();
    await shown.tap('allDatabases');
    expect(shown.databases.open, isNotNull);
    shown.mayClose = true;
    await shown.tap('databaseMenu');
    await shown.tap('database-blog');
    expect(shown.databases.open!.name, 'blog');
    expect(shown.asked, hasLength(2));
  });

  testWidgets('trouble with Docker leaves the server itself on offer', (tester) async {
    final shown = ShownDatabases(tester)..server.docker.problem = const DockerException(DockerTrouble.notAllowed);
    await shown.show();
    expect(find.text('This user may not use Docker on the server.'), findsOneWidget);
    await shown.tap('onServer-postgres');
    await tester.enterText(key('databaseName'), '');
    await tester.enterText(key('databasePort'), '70000');
    await shown.tap('connectDatabase');
    expect(find.text('Enter the name of the database'), findsOneWidget);
    expect(find.text('A number from 1 to 65535'), findsOneWidget);
    expect(shown.server.signIns, isEmpty);
    expect(key('saveDatabase'), findsNothing, reason: 'there is no saved host to keep it with');
  });

  testWidgets('MySQL on the server starts with its own user, and says how many rows a statement changed', (
    tester,
  ) async {
    final shown = ShownDatabases(tester);
    shown.server.onOpen = (database) => database.answer = (output) => output
      ..finish('Rows matched: 3  Changed: 2  Warnings: 0', affected: 2)
      ..finish('', affected: 1);
    await shown.show();
    await shown.tap('onServer-mysql');
    await shown.tap('connectDatabase');
    final signIn = shown.server.signIns.single;
    expect((signIn.username, signIn.database), ('root', 'mysql'));
    await shown.type('UPDATE orders SET total = 0');
    await shown.tap('runQuery');
    expect(find.text('2 rows affected'), findsOneWidget);
    expect(find.text('Rows matched: 3  Changed: 2  Warnings: 0'), findsOneWidget);
    expect(find.text('1 row affected'), findsOneWidget);
  });

  testWidgets('SQL Server on the server starts with its own user, and says that a statement ran or was stopped', (
    tester,
  ) async {
    final shown = ShownDatabases(tester);
    shown.server.onOpen = (database) => database.answer = (output) => output
      ..finish('')
      ..message(const StatementStopped());
    await shown.show();
    await shown.tap('onServer-mssql');
    await shown.tap('connectDatabase');
    final signIn = shown.server.signIns.single;
    expect((signIn.username, signIn.database), ('sa', 'master'));
    await shown.type('CREATE TABLE a (id int); SELECT * FROM a');
    await shown.tap('runQuery');
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('The statement was stopped.'), findsOneWidget);
  });

  testWidgets('a refused sign-in says what the database answered', (tester) async {
    final shown = ShownDatabases(tester)
      ..server.refusal = const DatabaseException(DatabaseProblem.refused, 'password authentication failed');
    await shown.show();
    await shown.open();
    expect(find.textContaining('password authentication failed'), findsOneWidget);
    expect(key('connectDatabase'), findsOneWidget);
  });

  testWidgets('a statement that chooses another database changes the name above the tables', (tester) async {
    final shown = ShownDatabases(tester);
    await shown.show();
    await shown.open();
    await shown.tap('relation-public.customers');
    await tester.enterText(key('filterTables'), 'customers');
    await tester.pumpAndSettle();
    shown.server.onOpen = (database) => database.answer = (_) => database.database = 'blog';
    await shown.type('USE blog');
    await shown.tap('runQuery');
    expect(shownText('databaseMenu', 'blog'), findsOneWidget);
    await shown.tap('showTables');
    expect(key('rowFilter'), findsNothing);
    await shown.tap('relation-public.orders');
    expect(key('cell-0-0'), findsOneWidget);
    expect(shown.server.signIns.last.database, 'blog');
  });

  testWidgets('on a phone the tables come back when another database is chosen behind a table', (tester) async {
    final shown = ShownDatabases(tester);
    await shown.show(size: _phone);
    await shown.open();
    final chosen = Completer<void>();
    shown.server.onOpen = (database) => database
      ..gate = chosen
      ..answer = (_) => database.database = 'blog';
    await shown.type('USE blog; SELECT sleep(10)');
    await tester.tap(key('runQuery'));
    await tester.pump();
    shown.databases.show(DatabaseView.relations);
    await tester.pump();
    await tester.tap(key('relation-public.customers'));
    await tester.pump();
    shown.server.onOpen = null;
    chosen.complete();
    await tester.pumpAndSettle();
    expect(shownText('databaseMenu', 'blog'), findsOneWidget);
    expect(key('relation-public.customers'), findsOneWidget);
  });

  testWidgets('a password that is not to be kept is not kept after a refusal either', (tester) async {
    final vault = await openVault(tester);
    final shown = ShownDatabases(tester, vault: vault, hostId: 'web')
      ..server.refusal = const DatabaseException(DatabaseProblem.refused, 'no');
    await shown.show();
    await shown.tap('container-shop-db-1');
    await tester.enterText(key('databasePort'), '5433');
    await shown.tap('saveDatabase');
    await shown.tap('connectDatabase');
    shown.server.refusal = null;
    await tester.tap(key('connectDatabase'));
    await settledOnce(tester, () => shown.databases.open != null, 'the database to open');
    expect(vault.databasesOn('web'), isEmpty);
  });

  testWidgets('a saved database opens with a tap, and can be deleted and brought back', (tester) async {
    final vault = await openVault(tester);
    final shown = ShownDatabases(tester, vault: vault, hostId: 'web');
    await shown.show();
    await shown.tap('container-shop-db-1');
    await tester.tap(key('connectDatabase'));
    await settledOnce(tester, () => shown.databases.open != null, 'the database to open');
    final id = vault.databasesOn('web').single.id;
    await shown.tap('allDatabases');
    await shown.tap('saved-$id');
    expect(shown.databases.open?.name, 'shop');
    await shown.tap('allDatabases');
    await shown.tap('savedActions-$id');
    await tester.tap(key('deleteDatabase'));
    await settledOnce(tester, () => key('saved-$id').evaluate().isEmpty, 'the database to leave the list');
    await tester.untilSaved(vault);
    await tester.tap(find.text('Undo'));
    await settledOnce(tester, () => key('saved-$id').evaluate().isNotEmpty, 'the database to come back');
    await tester.untilSaved(vault);
  });

  test('a row is copied as a spreadsheet takes it', () {
    expect(
      asTabSeparated([
        ['a', null, 'with\ttab', 'say "hi"'],
        ['1', '', 'x', 'y'],
      ]),
      'a\t\t"with\ttab"\t"say ""hi"""\n1\t\tx\ty',
    );
  });
}
