import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/files/files_platform.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/local_files.dart';
import 'package:tildeck/terminal/log_note.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/ui/logs_page.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'log_support.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';
import 'waits.dart';

class _Phone extends FilesPlatform {
  const _Phone();

  @override
  bool get isAndroid => true;
  @override
  bool get hasLocalFiles => false;
}

class _SavedCopies implements LocalFiles {
  _SavedCopies(this.dir);

  final Directory dir;
  final kept = <String, String>{};

  @override
  Future<List<PickedFile>> pickToUpload() async => const [];

  @override
  Future<File> downloadTarget(String name) async => File('${dir.path}/copy-of-$name');

  @override
  Future<String?> keep(File downloaded, String name) async {
    kept[name] = await downloaded.readAsString();
    return name;
  }
}

class _RefusedCopies extends _SavedCopies {
  _RefusedCopies(super.dir);

  @override
  Future<String?> keep(File downloaded, String name) async => throw PlatformException(code: 'save_file_failed');
}

void main() {
  final at = DateTime(2026, 10, 2, 9, 5);
  const web = '2026-10-02 09-05-00 ops@web.example.com.log';
  const db = '2026-10-01 09-05-00 ops@db.example.com.log';
  const other = '2026-10-03 09-05-00 root@10.0.0.7.log';

  late SessionLogs logs;
  late Directory dir;
  late DeviceSettingsStore settings;
  late Vault vault;

  Future<void> show(
    WidgetTester tester, {
    bool some = true,
    bool on = true,
    HostEntry? host,
    FilesPlatform platform = const FilesPlatform(),
    LocalFiles files = const DeviceFiles(),
  }) async {
    tester.window(const Size(1280, 800));
    vault = await tester.vaultWith([sampleHost('web', name: 'Shop front'), sampleHost('db', name: 'Archive')]);
    (logs, dir) = (await tester.runAsync(newLogs))!;
    if (some) {
      await tester.runAsync(() async {
        await saveLog(dir, 'ops@web.example.com', at, 'uptime\nload average: 0.10\n');
        await saveLog(dir, 'ops@db.example.com', at.subtract(const Duration(days: 1)), 'vacuum\nERROR: disk full\n');
        await saveLog(dir, 'root@10.0.0.7', at.add(const Duration(days: 1)), 'reboot\n');
      });
    }
    settings = DeviceSettingsStore(initial: DeviceSettings(sessionLogs: on));
    await tester.pumpWidget(
      localized(LogsPage(logs: logs, vault: vault, settings: settings, host: host, platform: platform, files: files)),
    );
    await tester.until(() => find.byType(CircularProgressIndicator).evaluate().isEmpty, 'the logs');
  }

  List<String> shown() => [
    for (final name in [other, web, db])
      if (byKey('log-$name').evaluate().isNotEmpty) name,
  ];

  Future<void> confirm(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.tap(byKey('confirmDeleteLogs'));
  }

  testWidgets('without logs the page says how to turn saving on, and does it', (tester) async {
    await show(tester, some: false, on: false);
    expect(find.textContaining('not encrypted'), findsOneWidget);
    await tester.tap(byKey('turnLogsOn'));
    await tester.pumpAndSettle();
    expect(settings.value.sessionLogs, isTrue);
    expect(find.textContaining('the next session you open is saved here'), findsOneWidget);
  });

  testWidgets('logs are listed under their hosts and dates, and found by name and by text', (tester) async {
    await show(tester);
    expect(shown(), [other, web, db]);
    expect(find.text('Shop front'), findsOneWidget);
    expect(find.text('Fri, Oct 2, 2026'), findsOneWidget);
    expect(find.textContaining('3 logs'), findsOneWidget);

    await tester.tap(find.text('By host'));
    await tester.pumpAndSettle();
    expect(find.text('Shop front'), findsNWidgets(2), reason: 'the heading and the log');

    await tester.type('searchLogs', 'archive');
    expect(shown(), [db]);
    await tester.type('searchLogs', 'disk FULL');
    await tester.until(() => shown().isNotEmpty, 'the text to be searched');
    expect(shown(), [db]);
    expect(find.text('ERROR: disk full'), findsOneWidget);

    await tester.tap(byKey('log-$db'));
    await tester.until(() => find.text('1/1').evaluate().isNotEmpty, 'the match in the log');
    final reader = tester.widget<CodeEditor>(byKey('logText'));
    expect(reader.readOnly, isTrue);
    expect(reader.controller!.text, 'vacuum\nERROR: disk full\n');

    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text']);
      return null;
    });
    await tester.tap(byKey('copyLog'));
    await tester.pumpAndSettle();
    expect(copied, ['vacuum\nERROR: disk full\n']);
  });

  testWidgets('a log can be bookmarked and commented, and found by both', (tester) async {
    await show(tester);
    expect(byKey('bookmarkedLogs'), findsNothing);
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('bookmarkLog'));
    await tester.until(() => byKey('bookmarkedLogs').evaluate().isNotEmpty, 'the bookmark');

    await tester.tap(byKey('log-$db'));
    await tester.until(() => byKey('logText').evaluate().isNotEmpty, 'the log');
    await tester.pumpAndSettle();
    await tester.tap(byKey('logViewMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('commentLog'));
    await tester.until(() => byKey('logComment').evaluate().isNotEmpty, 'the question');
    await tester.enterText(byKey('logComment'), 'The night the disk filled up');
    await tester.tap(byKey('saveLogComment'));
    await tester.until(() => byKey('logNote').evaluate().isNotEmpty, 'the comment');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.until(
      () => find.text('The night the disk filled up').evaluate().isNotEmpty,
      'the comment in the list',
    );

    await tester.tap(byKey('bookmarkedLogs'));
    await tester.pumpAndSettle();
    expect(shown(), [web]);
    await tester.tap(byKey('bookmarkedLogs'));
    await tester.type('searchLogs', 'night filled');
    expect(shown(), [db]);
  });

  testWidgets('a comment and a bookmark made in two places are both kept', (tester) async {
    await show(tester);
    final file = File('${dir.path}/$web');
    await tester.runAsync(() => writeLogNote(file, (bookmarked: true, comment: 'The first words')));
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('commentLog'));
    await tester.until(() => byKey('logComment').evaluate().isNotEmpty, 'the question');
    expect(tester.widget<TextField>(byKey('logComment')).controller!.text, 'The first words');
    await tester.enterText(byKey('logComment'), 'The first words, and more');
    await tester.tap(byKey('saveLogComment'));
    await tester.pumpAndSettle();
    await tester.until(() => find.text('The first words, and more').evaluate().isNotEmpty, 'the comment');
    expect(await tester.runAsync(() => readLogNote(file)), (bookmarked: true, comment: 'The first words, and more'));
  });

  testWidgets('a bookmark that cannot be saved is not shown', (tester) async {
    await show(tester);
    await tester.runAsync(() => File('${dir.path}/notes').writeAsString('in the way'));
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('bookmarkLog'));
    await tester.until(() => find.textContaining('Not saved').evaluate().isNotEmpty, 'the message');
    expect(byKey('logBookmarked'), findsNothing);
  });

  testWidgets('one log, several, or all of them are deleted, after a question', (tester) async {
    await show(tester);
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteLog'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(shown(), hasLength(3));

    await tester.longPress(byKey('log-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('log-$db'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(byKey('deleteSelected'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 logs?'), findsOneWidget);
    await confirm(tester);
    await tester.until(() => shown().length == 1, 'the logs to be deleted');
    expect(dir.listSync().whereType<File>(), hasLength(1));

    await tester.tap(byKey('logsMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteShownLogs'));
    await confirm(tester);
    await tester.until(() => find.textContaining('No session logs yet').evaluate().isNotEmpty, 'an empty page');
    expect(dir.listSync().whereType<File>(), isEmpty);
  });

  testWidgets('turning saving off keeps the logs, and the page offers to delete them', (tester) async {
    await show(tester, on: false);
    expect(shown(), hasLength(3));
    await tester.tap(byKey('deleteAllLogs'));
    await confirm(tester);
    await tester.until(() => dir.listSync().whereType<File>().isEmpty, 'the logs to be deleted');
  });

  testWidgets('a host shows its own logs, and the rest when asked', (tester) async {
    await show(tester, host: sampleHost('web', name: 'Shop front'));
    expect(shown(), [web]);
    tester.widget<InputChip>(byKey('logsOfHost')).onDeleted!();
    await tester.pumpAndSettle();
    expect(shown(), hasLength(3));
  });

  testWidgets('a log that is being written can be read and not deleted', (tester) async {
    await show(tester, some: false);
    final open = (await tester.runAsync(() async {
      final log = await logs.start('ops@web.example.com', at);
      log.add('still going\n');
      return log;
    }))!;
    addTearDown(open.close);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(localized(LogsPage(logs: logs, vault: vault, settings: settings)));
    await tester.until(() => shown().isNotEmpty, 'the log');
    expect(find.textContaining('Recording now'), findsOneWidget);
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    expect(tester.widget<PopupMenuItem<VoidCallback>>(byKey('deleteLog')).enabled, isFalse);
  });

  testWidgets('a phone saves a copy where the user chooses', (tester) async {
    final copies = _SavedCopies((await tester.runAsync(newLogs))!.$2);
    await show(tester, platform: const _Phone(), files: copies);
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveLogCopy'));
    await tester.until(() => copies.kept.isNotEmpty, 'the copy');
    expect(copies.kept, {web: 'uptime\nload average: 0.10\n'});
    await tester.tap(byKey('logsMenu'));
    await tester.pumpAndSettle();
    expect(byKey('openLogsFolder'), findsNothing);
  });

  testWidgets('a session is saved while saving is on, and its log is reached from the host', (tester) async {
    final (logs, dir) = (await tester.runAsync(newLogs))!;
    final app = await Shell.start(tester, logs: logs, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('router> show version\r\n');
    await app.until(() => dir.listSync().whereType<File>().any((f) => f.lengthSync() > 0), 'the log');

    await app.tap('nav-hosts');
    await app.tap('hostMenu-alpha');
    await app.tap('hostLogs');
    await app.until(() => find.textContaining('Recording now').evaluate().isNotEmpty, 'the log in the list');
    expect(find.text('alpha'), findsWidgets);
  });

  testWidgets('a password the app typed stays out of the log also after the vault locks', (tester) async {
    final (logs, dir) = (await tester.runAsync(newLogs))!;
    final app = await Shell.start(tester, logs: logs, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    await app.settle();
    final typed = testSecret();
    String log() => dir.listSync().whereType<File>().single.readAsStringSync();
    tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.typePassword(typed);
    app.connector.last('alpha.test').send('$typed, once\r\n\$ ');
    await app.until(() => log().contains(', once'), 'the log');
    expect(log().contains(typed), isFalse);

    await app.lock();
    app.connector.last('alpha.test').send('$typed, twice\r\n\$ ');
    await app.until(() => log().contains(', twice'), 'the log');
    expect(log().contains(typed), isFalse);
  });

  testWidgets('a new vault never shows the logs of an erased one, also when they could not be deleted then', (
    tester,
  ) async {
    logsEndWithVault = true;
    addTearDown(() => logsEndWithVault = Platform.isAndroid);
    final (_, dir) = (await tester.runAsync(newLogs))!;
    final logs = _StuckLogs(folder: () async => dir);
    addTearDown(() => dir.create());
    final app = await Shell.start(tester, logs: logs);
    await tester.runAsync(() => saveLog(dir, 'ops@web', DateTime(2026, 12), 'secret'));
    await tester.runAsync(app.vault.erase);
    await app.settle();
    expect(dir.listSync().whereType<File>(), hasLength(1), reason: 'the deletion failed');
    _StuckLogs.stuck = false;
    await tester.runAsync(() => app.vault.create(app.secret));
    expect(dir.existsSync(), isFalse);
  });

  testWidgets('a shorter time to keep logs that could not be saved deletes none', (tester) async {
    final (logs, dir) = (await tester.runAsync(newLogs))!;
    await tester.runAsync(() => saveLog(dir, 'ops@web', DateTime(2024), 'old'));
    final vault = await tester.vaultWith([]);
    final file = File('${dir.path}/settings/settings.json');
    var full = true;
    final store = DeviceSettingsStore(
      resolveFile: () async => full ? throw const FileSystemException('disk full') : file,
    );
    await tester.pumpWidget(
      TildeckApp(
        vault: vault,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(),
        settings: store,
        logs: logs,
      ),
    );
    final draft = SettingsDraft(vault, store)..setDevice(store.value.copyWith(sessionLogDays: () => 7));
    addTearDown(draft.dispose);
    Object? problem;
    draft.save().catchError((Object e) => problem = e).ignore();
    await tester.until(() => problem != null, 'the failure');
    await tester.saved();
    expect(problem, isA<FileSystemException>());
    expect(await tester.runAsync(logs.saved), hasLength(1));
    full = false;
    draft.save().ignore();
    await tester.until(() => dir.listSync().whereType<File>().isEmpty, 'the old log to be deleted');
  });

  testWidgets('turning saving off also stops the logs of the open sessions', (tester) async {
    final (logs, dir) = (await tester.runAsync(newLogs))!;
    final app = await Shell.start(tester, logs: logs, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('before\r\n');
    await app.until(() => dir.listSync().whereType<File>().any((f) => f.lengthSync() > 0), 'the log');

    await app.settings.update(app.settings.value.copyWith(sessionLogs: false));
    await app.settle();
    app.connector.last('alpha.test').send('after\r\n');
    await app.settle();
    final log = (await tester.runAsync(logs.saved))!.single;
    expect(log.recording, isFalse);
    expect(log.file.readAsStringSync(), 'before\n');
  });

  testWidgets('a log too long for the clipboard of a phone is not called copied', (tester) async {
    await show(tester, some: false, platform: const _Phone());
    await tester.runAsync(() => saveLog(dir, 'ops@web.example.com', at, 'line of text\n' * 40000));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      localized(LogsPage(logs: logs, vault: vault, settings: settings, platform: const _Phone())),
    );
    await tester.until(() => shown().isNotEmpty, 'the log');
    await tester.tap(byKey('log-$web'));
    await tester.until(() => byKey('copyLog').evaluate().isNotEmpty, 'the text');
    await tester.tap(byKey('copyLog'));
    await tester.pump();
    expect(find.text('Copied'), findsNothing);
    expect(find.textContaining('too long'), findsWidgets);
  });

  testWidgets('a copy the phone refuses to save is reported', (tester) async {
    await show(tester, platform: const _Phone(), files: _RefusedCopies((await tester.runAsync(newLogs))!.$2));
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveLogCopy'));
    await tester.until(() => find.textContaining('The copy was not saved').evaluate().isNotEmpty, 'the problem');
  });
}

class _StuckLogs extends SessionLogs {
  const _StuckLogs({required super.folder});

  static var stuck = true;

  @override
  Future<void> deleteFolder() async => stuck ? throw const FileSystemException('stuck') : await super.deleteFolder();
}
