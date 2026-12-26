import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/ui/log_view_page.dart';
import 'package:tildeck/ui/logs_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/ui/terminal_side_panel.dart';

import 'android_keyboard.dart';
import 'log_support.dart';
import 'shell_harness.dart';

void main() {
  late String old;

  Future<Shell> start(WidgetTester tester, {Size size = const Size(1280, 800)}) async {
    return Shell.start(
      tester,
      size: size,
      device: const DeviceSettings(sessionLogs: true),
      logFolder: (await tester.runAsync(newLogs))!.$2,
      withLogs: (logs) async {
        final at = DateTime(2026, 10, 1, 9, 5);
        old = (await saveLog(logs, 'alpha.test', at, 'uptime\nload 0.10\n', hostId: 'alpha')).id;
      },
    );
  }

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  testWidgets('the logs are a tab on the desktop, and the shortcuts of the app work there', (tester) async {
    final shell = await start(tester);
    await shell.tap('host-beta');
    await shell.tap('nav-history');
    await shell.tap('openLogs');
    await shell.until(() => shell.shows('log-$old'), 'the logs');
    expect(tester.getSize(find.byType(LogsPage)).width, lessThan(1280 - 200), reason: 'beside the sidebar');
    expect(find.descendant(of: shell.key('tab-1'), matching: find.text('Session logs')), findsOneWidget);

    await shell.tap('log-$old');
    await shell.until(() => shell.shows('logText'), 'the text');
    await ctrl(tester, LogicalKeyboardKey.tab);
    await ctrl(tester, LogicalKeyboardKey.tab);
    await shell.settle();
    expect(find.byType(TerminalPanel), findsOneWidget);
    await shell.tap('tab-1');
    expect(shell.key('logText'), findsOneWidget, reason: 'the log is where it was left');
    await shell.back();
    expect(shell.shows('log-$old'), isTrue);

    await tester.tap(shell.key('tab-1'), buttons: kMiddleMouseButton);
    await shell.settle();
    expect(find.byType(LogsPage), findsNothing);
    expect(shell.shows('tab-1'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a log that cannot be opened for long does not hold the connection back', (tester) async {
    final shell = await Shell.start(
      tester,
      device: const DeviceSettings(sessionLogs: true),
      logsOf: (vault) => SessionLogs(vault, folder: () => Completer<Directory>().future),
    );
    await shell.tap('host-beta');
    expect(shell.connector.opened, isEmpty);
    await tester.pump(const Duration(seconds: 3));
    await shell.settle();
    expect(shell.connector.opened.keys, ['beta.test']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the logs of a host open beside its terminal, which goes on taking what is typed', (tester) async {
    final shell = await start(tester);
    await shell.tap('host-alpha');
    await tester.tap(shell.key('tab-0'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('tabLogs');
    await shell.until(() => shell.shows('log-$old'), 'the logs beside the terminal');
    await shell.tap('log-$old');
    await shell.until(() => shell.shows('logText'), 'the text');
    final (panel, terminal) = (
      tester.getRect(find.byType(TerminalSidePanel)),
      tester.getRect(find.byType(TerminalPanel)),
    );
    expect(panel.contains(tester.getCenter(find.byType(LogViewPage))), isTrue);
    expect(terminal.right, lessThanOrEqualTo(panel.left + 1));

    await shell.until(() => shell.connector.opened['alpha.test'] != null, 'the connection');
    await tester.tap(find.byType(TerminalPanel));
    await shell.settle();
    await typeWithKeyboard(tester, 'ls');
    await shell.settle();
    expect(shell.connector.last('alpha.test').typed, 'ls');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the back key of Android stays with the app while a log is open', (tester) async {
    bool? appTakesBack;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') appTakesBack = call.arguments as bool;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final shell = await start(tester);
    await shell.tap('nav-history');
    await shell.tap('openLogs');
    await shell.until(() => shell.shows('log-$old'), 'the logs');
    expect(appTakesBack, isTrue);
    await shell.tap('log-$old');
    await shell.back();
    expect(appTakesBack, isTrue);

    await shell.tap('nav-hosts');
    await shell.tap('host-alpha');
    await tester.tap(shell.key('tab-1'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('tabLogs');
    await shell.until(() => shell.shows('log-$old'), 'the logs beside the terminal');
    expect(appTakesBack, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a deleted log takes its tab with it', (tester) async {
    final shell = await start(tester);
    await shell.tap('host-alpha');
    await shell.until(() => shell.connector.opened['alpha.test'] != null, 'the connection');
    await shell.settle();
    shell.connector.last('alpha.test').send('hello\r\n');
    await shell.settle();
    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    if (shell.shows('confirmClose')) await shell.tap('confirmClose');
    await shell.tap('nav-history');
    await shell.until(() => find.byTooltip('Open the session log').evaluate().isNotEmpty, 'the log in the history');
    await tester.tap(find.byTooltip('Open the session log'));
    await shell.until(() => shell.shows('logText'), 'the text');
    expect(shell.shows('tab-0'), isTrue);
    await shell.tap('logViewMenu');
    await shell.tap('deleteLog');
    await shell.tap('confirmDeleteLogs');
    await shell.until(() => !shell.shows('tab-0'), 'the tab to close');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a phone the logs stay a page of their own', (tester) async {
    final shell = await start(tester, size: const Size(360, 740));
    await shell.tap('host-alpha');
    await shell.tap('sessionMenu');
    await shell.tap('tabLogs');
    await shell.until(() => shell.shows('log-$old'), 'the logs');
    expect(tester.getSize(find.byType(LogsPage)), const Size(360, 740));
    await shell.back();
    expect(find.byType(TerminalPanel), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
