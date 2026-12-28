import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/files/files_platform.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/local_files.dart';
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

class _SavedCopies extends LocalFiles {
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
  late String web, db, other;

  late SessionLogs logs;
  late Directory dir;
  late DeviceSettingsStore settings;
  late PersonalVault vault;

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
    (logs, dir) = (await tester.runAsync(() => newLogs(vault: vault)))!;
    if (some) {
      await tester.runAsync(() async {
        Future<String> save(String label, DateTime at, String text, {String? hostId}) async =>
            (await saveLog(logs, label, at, text, hostId: hostId)).id;
        web = await save('ops@web.example.com', at, 'uptime\nload average: 0.10\n', hostId: 'web');
        final before = at.subtract(const Duration(days: 1));
        db = await save('ops@db.example.com', before, 'vacuum\nERROR: disk full\n', hostId: 'db');
        other = await save('root@10.0.0.7', at.add(const Duration(days: 1)), 'reboot\n');
      });
    }
    settings = DeviceSettingsStore(initial: DeviceSettings(sessionLogs: on));
    await tester.pumpWidget(
      localized(
        LogsPage(
          logs: logs,
          vault: vault,
          settings: settings,
          host: host == null ? null : vault.at(host),
          platform: platform,
          files: files,
        ),
      ),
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
    expect(find.textContaining('encrypted'), findsOneWidget);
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
    final log = (await tester.resultOf(logs.saved)).singleWhere((log) => log.id == web);
    await tester.resultOf(() => logs.changeNote(log, bookmarked: true, comment: 'The first words'));
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('commentLog'));
    await tester.until(() => byKey('logComment').evaluate().isNotEmpty, 'the question');
    expect(tester.widget<TextField>(byKey('logComment')).controller!.text, 'The first words');
    await tester.enterText(byKey('logComment'), 'The first words, and more');
    await tester.tap(byKey('saveLogComment'));
    await tester.pumpAndSettle();
    await tester.until(() => find.text('The first words, and more').evaluate().isNotEmpty, 'the comment');
    expect(await tester.resultOf(() => logs.noteOf(log)), (bookmarked: true, comment: 'The first words, and more'));
  });

  testWidgets('a bookmark that cannot be saved is not shown', (tester) async {
    await show(tester);
    await tester.runAsync(() => Directory('${encryptedIn(dir).path}/$web.json.tmp').create());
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
    expect(logFilesIn(dir), hasLength(1));

    await tester.tap(byKey('logsMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteShownLogs'));
    await confirm(tester);
    await tester.until(() => find.textContaining('No session logs yet').evaluate().isNotEmpty, 'an empty page');
    expect(logFilesIn(dir), isEmpty);
  });

  testWidgets('turning saving off keeps the logs, and the page offers to delete them', (tester) async {
    await show(tester, on: false);
    expect(shown(), hasLength(3));
    await tester.tap(byKey('deleteAllLogs'));
    await confirm(tester);
    await tester.until(() => logFilesIn(dir).isEmpty, 'the logs to be deleted');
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
    final open = await tester.resultOf(() async {
      final log = await logs.start(label: 'ops@web.example.com', hostId: 'web', at: at);
      log.add('still going\n');
      web = (await logs.saved()).single.id;
      return log;
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(localized(LogsPage(logs: logs, vault: vault, settings: settings)));
    await tester.until(() => byKey('log-$web').evaluate().isNotEmpty, 'the log');
    expect(find.textContaining('Recording now'), findsOneWidget);
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    expect(tester.widget<PopupMenuItem<VoidCallback>>(byKey('deleteLog')).enabled, isFalse);
    await tester.resultOf(open.close);
  });

  testWidgets('a copy is saved in plain text where the user chooses', (tester) async {
    final copies = _SavedCopies((await tester.runAsync(newLogs))!.$2);
    await show(tester, files: copies);
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveLogCopy'));
    await tester.until(() => copies.kept.isNotEmpty, 'the copy');
    expect(copies.kept, {'2026-10-02 09-05-00 ops@web.example.com.log': 'uptime\nload average: 0.10\n'});
  });

  testWidgets('a copy of a damaged log says that it is not whole', (tester) async {
    final copies = _SavedCopies((await tester.runAsync(newLogs))!.$2);
    await show(tester, files: copies);
    await tester.runAsync(() async {
      final text = File('${encryptedIn(dir).path}/$web.log');
      await text.writeAsBytes((await text.readAsBytes())..last ^= 1);
    });
    await tester.tap(byKey('logMenu-$web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveLogCopy'));
    await tester.until(() => find.textContaining('damaged').evaluate().isNotEmpty, 'the message');
  });

  testWidgets('a session is saved while saving is on, and its log is reached from the host', (tester) async {
    final dir = (await tester.runAsync(newLogs))!.$2;
    final app = await Shell.start(tester, logFolder: dir, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('router> show version\r\n');
    await app.until(() => logFilesIn(dir).any((f) => f.lengthSync() > 0), 'the log');

    await app.tap('nav-hosts');
    await app.tap('hostMenu-alpha');
    await app.tap('hostLogs');
    await app.until(() => find.textContaining('Recording now').evaluate().isNotEmpty, 'the log in the list');
    expect(find.text('alpha'), findsWidgets);
  });

  testWidgets('a password the app typed stays out of the log also after the vault locks', (tester) async {
    final dir = (await tester.runAsync(newLogs))!.$2;
    final app = await Shell.start(tester, logFolder: dir, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    await app.settle();
    final typed = testSecret();
    tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.typePassword(typed);
    app.connector.last('alpha.test').send('$typed, once\r\n\$ ');
    await app.lock();
    app.connector.last('alpha.test').send('$typed, twice\r\n\$ ');
    await app.settle();
    await app.unlock();
    final text = await tester.resultOf(() async {
      await app.logs!.closeAll();
      return onlyTextIn(app.logs!);
    });
    expect(text.contains(typed), isFalse);
    expect(text, endsWith('********, once\n\$ ********, twice\n\$ '));
  });

  testWidgets('a shorter time to keep logs that could not be saved deletes none', (tester) async {
    final vault = await tester.vaultWith([]);
    var full = true;
    late final File file;
    final store = DeviceSettingsStore(
      resolveFile: () async => full ? throw const FileSystemException('disk full') : file,
    );
    Future<int?> keepDays() async {
      await store.loaded;
      return store.value.sessionLogDays;
    }

    final (logs, dir) = (await tester.runAsync(() => newLogs(vault: vault, keepDays: keepDays)))!;
    file = File('${dir.path}/settings/settings.json');
    await tester.runAsync(() => saveLog(logs, 'ops@web', DateTime(2024), 'old'));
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
    expect(await tester.resultOf(logs.saved), hasLength(1));
    full = false;
    draft.save().ignore();
    await tester.until(() => logFilesIn(dir).isEmpty, 'the old log to be deleted');
  });

  testWidgets('a shorter time to keep logs deletes the older ones at once', (tester) async {
    final vault = await tester.vaultWith([]);
    final store = DeviceSettingsStore(initial: const DeviceSettings(sessionLogDays: null));
    final (logs, dir) = (await tester.runAsync(
      () => newLogs(vault: vault, keepDays: () async => store.value.sessionLogDays),
    ))!;
    await tester.runAsync(() => saveLog(logs, 'ops@web', DateTime(2024), 'old'));
    await tester.pumpWidget(
      TildeckApp(
        vault: vault,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(),
        settings: store,
        logs: logs,
      ),
    );
    await store.update(store.value.copyWith(sessionLogDays: () => 7));
    await tester.until(() => logFilesIn(dir).isEmpty, 'the old log to be deleted');
  });

  testWidgets('a session leaves no log until saving is turned on', (tester) async {
    final dir = (await tester.runAsync(newLogs))!.$2;
    final app = await Shell.start(tester, logFolder: dir);
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('before\r\n');
    await app.settle();
    expect(await tester.resultOf(app.logs!.saved), isEmpty);

    await app.settings.update(app.settings.value.copyWith(sessionLogs: true));
    await app.tap('nav-hosts');
    await app.tap('host-beta');
    await app.until(() => app.connector.opened['beta.test'] != null, 'the next connection');
    app.connector.last('beta.test').send('after\r\n');
    await app.until(() => logFilesIn(dir).any((f) => f.lengthSync() > 0), 'the log');
    await app.settings.update(app.settings.value.copyWith(sessionLogs: false));
    await app.settle();
    expect(await tester.resultOf(() => onlyTextIn(app.logs!)), 'after\n');
  });

  testWidgets('turning saving off also stops the logs of the open sessions', (tester) async {
    final dir = (await tester.runAsync(newLogs))!.$2;
    final app = await Shell.start(tester, logFolder: dir, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('before\r\n');
    await app.until(() => logFilesIn(dir).any((f) => f.lengthSync() > 0), 'the log');

    await app.settings.update(app.settings.value.copyWith(sessionLogs: false));
    await app.settle();
    app.connector.last('alpha.test').send('after\r\n');
    await app.settle();
    final log = (await tester.resultOf(app.logs!.saved)).single;
    expect(log.recording, isFalse);
    expect(await tester.resultOf(() => onlyTextIn(app.logs!)), 'before\n');
  });

  testWidgets('closing the window ends the logs of the open sessions with their last words', (tester) async {
    final dir = (await tester.runAsync(newLogs))!.$2;
    final app = await Shell.start(
      tester,
      logFolder: dir,
      device: const DeviceSettings(sessionLogs: true, confirmClose: false),
    );
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('last words\r\n');
    await tester.pump();
    expect(await tester.resultOf(tester.binding.handleRequestAppExit), AppExitResponse.exit);
    expect((await tester.resultOf(app.logs!.saved)).single.recording, isFalse);
    expect(await tester.resultOf(() => onlyTextIn(app.logs!)), 'last words\n');
  });

  testWidgets('closing for an update ends the logs of the open sessions with their last words too', (tester) async {
    final dir = (await tester.runAsync(newLogs))!.$2;
    final app = await Shell.start(tester, logFolder: dir, device: const DeviceSettings(sessionLogs: true));
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    await app.tap('nav-settings');
    final closing = tester.widget<SettingsPage>(find.byType(SettingsPage)).closing!;
    app.connector.last('alpha.test').send('last words\r\n');
    await tester.pump();
    await tester.untilDone(closing.leave, 'the end');
    expect((await tester.resultOf(app.logs!.saved)).single.recording, isFalse);
    expect(await tester.resultOf(() => onlyTextIn(app.logs!)), 'last words\n');
  });

  testWidgets('a log too long for the clipboard of a phone is not called copied', (tester) async {
    await show(tester, some: false, platform: const _Phone());
    web = (await tester.resultOf(() => saveLog(logs, 'ops@web.example.com', at, 'line of text\n' * 40000))).id;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      localized(LogsPage(logs: logs, vault: vault, settings: settings, platform: const _Phone())),
    );
    await tester.until(() => byKey('log-$web').evaluate().isNotEmpty, 'the log');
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
