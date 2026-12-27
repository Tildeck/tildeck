import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/local_files.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/ui/history_page.dart';
import 'package:tildeck/ui/logs_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'log_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

class _Copies extends LocalFiles {
  _Copies(this.dir);

  final Directory dir;
  final kept = <String>[];

  @override
  Future<List<PickedFile>> pickToUpload() async => const [];
  @override
  Future<File> downloadTarget(String name) async => File('${dir.path}/$name');
  @override
  Future<String?> keep(File downloaded, String name) async {
    kept.add(await downloaded.readAsString());
    return name;
  }
}

void main() {
  final at = DateTime(2026, 10, 2, 9, 5);
  final password = testSecret();
  late PersonalVault vault;
  late SessionLogs logs;
  late String here;

  SessionLogEntry fromPhone(String text, {String id = 'there', DateTime? startedAt}) => logFromAnotherDevice(
    id,
    text,
    hostId: 'db',
    label: 'ops@db.example.com',
    at: startedAt ?? at,
    connections: const ['c0'],
  );

  Future<void> prepare(WidgetTester tester) async {
    tester.window(const Size(1280, 800));
    await tester.runAsync(() async {
      vault = await newVault([
        sampleHost('web', name: 'Shop front'),
        sampleHost('db', name: 'Archive'),
      ], password: password);
      (logs, _) = await newLogs(vault: vault);
      here = (await saveLog(logs, 'ops@web.example.com', at, 'uptime\n', hostId: 'web')).id;
    });
  }

  Future<void> show(WidgetTester tester, {LocalFiles files = const DeviceFiles()}) async {
    await prepare(tester);
    await tester.pumpWidget(
      localized(LogsPage(logs: logs, vault: vault, settings: DeviceSettingsStore(), files: files)),
    );
    await tester.until(() => byKey('log-$here').evaluate().isNotEmpty, 'the logs');
  }

  String shownText(WidgetTester tester) => tester.widget<CodeEditor>(byKey('logText')).controller!.text;

  testWidgets('a log that syncs while the page is open appears there, and what was selected stays so', (tester) async {
    await show(tester);
    await tester.longPress(byKey('log-$here'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.untilDone(() => vault.put(fromPhone('vacuum\n')), 'the log to arrive');
    await tester.until(() => byKey('log-there').evaluate().isNotEmpty, 'the new log');
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.textContaining('From \u2068Pixel 9\u2069'), findsOneWidget);
    expect(find.text('Archive'), findsOneWidget);
  });

  testWidgets('a log of which only the end was synced says so when it is read and when it is copied', (tester) async {
    final copies = _Copies((await tester.runAsync(newLogs))!.$2);
    await show(tester, files: copies);
    final long = [for (var i = 0; i < 40000; i++) 'line $i\n'].join();
    await tester.untilDone(() => vault.put(fromPhone(long)), 'the log to arrive');
    await tester.until(() => byKey('log-there').evaluate().isNotEmpty, 'the new log');
    await tester.tap(byKey('log-there'));
    await tester.until(() => byKey('logText').evaluate().isNotEmpty, 'the text');
    expect(byKey('logSyncedPart'), findsOneWidget);
    expect(byKey('logCut'), findsNothing);
    expect(shownText(tester), endsWith('line 39999\n'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('logViewMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveLogCopy'));
    await tester.until(() => find.byType(SnackBar).evaluate().isNotEmpty, 'the message');
    expect(find.descendant(of: find.byType(SnackBar), matching: find.textContaining('were synced')), findsOneWidget);
    expect(copies.kept.single, endsWith('line 39999\n'));
    expect(copies.kept.single.length, lessThan(long.length));
  });

  testWidgets('locking takes the names and the text of the logs away, and unlocking shows them again', (tester) async {
    await show(tester);
    await tester.untilDone(() => vault.put(fromPhone('marker in the text\n')), 'the log to arrive');
    await tester.until(() => byKey('log-there').evaluate().isNotEmpty, 'the new log');
    await tester.tap(byKey('log-there'));
    await tester.until(() => byKey('logText').evaluate().isNotEmpty, 'the text');
    await tester.pumpAndSettle();
    await tester.tap(byKey('logViewMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('bookmarkLog'));
    await tester.until(() => byKey('logNote').evaluate().isNotEmpty, 'the bookmark');

    vault.lock();
    await tester.pump();
    expect(find.byType(CodeEditor, skipOffstage: false), findsNothing);
    expect(find.text('Shop front', skipOffstage: false), findsNothing);
    expect(find.textContaining('ops@', skipOffstage: false), findsNothing);
    expect(await tester.resultOf(() => vault.unlock(password)), isTrue);
    await tester.until(() => byKey('logText').evaluate().isNotEmpty, 'the text');
    expect(shownText(tester), 'marker in the text\n');
    expect(byKey('logNote'), findsOneWidget, reason: 'the bookmark made before the lock');
    await tester.pageBack();
    await tester.until(() => byKey('log-$here').evaluate().isNotEmpty, 'the logs');
  });

  testWidgets('a line of another device in the history opens its log once that is synced', (tester) async {
    await prepare(tester);
    final connection = ConnectionLogEntry(
      id: 'c0',
      hostId: 'db',
      label: 'ops@db.example.com',
      device: 'Pixel 9',
      startedAt: at,
    );
    await tester.untilDone(() => vault.put(connection), 'the connection');
    await tester.pumpWidget(
      localized(HistoryPage(vault: vault, onReconnect: (_) {}, logs: logs, settings: DeviceSettingsStore())),
    );
    await tester.pumpAndSettle();
    expect(byKey('historyLog-0'), findsNothing);
    await tester.untilDone(() => vault.put(fromPhone('vacuum\n')), 'the log to arrive');
    await tester.until(() => byKey('historyLog-0').evaluate().isNotEmpty, 'the log of the line');
    await tester.tap(byKey('historyLog-0'));
    await tester.until(() => byKey('logText').evaluate().isNotEmpty, 'the text');
    expect(shownText(tester), 'vacuum\n');
    expect(find.textContaining('From \u2068Pixel 9\u2069'), findsOneWidget);
  });

  testWidgets('a synced log deleted from the list is gone from the vault', (tester) async {
    await show(tester);
    await tester.untilDone(() => vault.put(fromPhone('vacuum\n')), 'the log to arrive');
    await tester.until(() => byKey('log-there').evaluate().isNotEmpty, 'the new log');
    await tester.tap(byKey('logMenu-there'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteLog'));
    await tester.pumpAndSettle();
    expect(find.textContaining('from your account'), findsOneWidget);
    await tester.tap(byKey('confirmDeleteLogs'));
    await tester.until(() => find.text('Log deleted').evaluate().isNotEmpty, 'the message');
    await tester.until(() => byKey('log-there').evaluate().isEmpty, 'the log to go');
    expect(vault.sessionLogs, isEmpty);
    expect(byKey('log-$here'), findsOneWidget);
  });
}
