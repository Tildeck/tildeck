import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/settings/shortcuts.dart';
import 'package:tildeck/vault/vault.dart';

import 'shell_harness.dart';

const _ctrl = LogicalKeyboardKey.controlLeft;
const _shift = LogicalKeyboardKey.shiftLeft;

void main() {
  Future<void> press(Shell shell, List<LogicalKeyboardKey> held, LogicalKeyboardKey key) async {
    for (final modifier in held) {
      await shell.tester.sendKeyDownEvent(modifier);
    }
    await shell.tester.sendKeyEvent(key);
    for (final modifier in held.reversed) {
      await shell.tester.sendKeyUpEvent(modifier);
    }
    await shell.settle();
  }

  bool canUse(Shell shell) => shell.tester.widget<FilledButton>(shell.key('useShortcut')).onPressed != null;

  Finder keysOf(Shell shell, String command, String keys) =>
      find.descendant(of: shell.key('shortcut-$command'), matching: find.text(keys));

  testWidgets('new keys are pressed, saved with the one bar, and work in place of the old ones', (tester) async {
    final shell = await Shell.start(tester);
    await shell.tap('showShortcuts');
    await shell.tap('shortcut-lock');
    expect(canUse(shell), isFalse);
    await press(shell, [], LogicalKeyboardKey.keyQ);
    expect(shell.shows('shortcutRefused'), isTrue);
    await press(shell, [_ctrl], LogicalKeyboardKey.keyQ);
    expect(shell.shows('shortcutRefused'), isFalse);
    expect(shell.shows('shortcutFromPrograms'), isTrue);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyQ);
    expect(shell.shows('shortcutFromPrograms'), isFalse);
    await press(shell, [], LogicalKeyboardKey.enter);
    expect(keysOf(shell, 'lock', 'Ctrl+Shift+Q'), findsOneWidget);
    expect(shell.settings.value.shortcuts, const AppShortcuts(), reason: 'nothing is stored before saving');
    await shell.tap('saveSettings');
    expect(shell.shows('saveBar'), isFalse);

    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyL);
    expect(shell.vault.status, VaultStatus.unlocked);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyQ);
    expect(shell.vault.status, VaultStatus.locked);
  });

  testWidgets('the keys of Termius for what this device has not reach the shell', (tester) async {
    final shell = await Shell.start(tester, device: const DeviceSettings(shortcuts: AppShortcuts.termius));
    await shell.tap('host-alpha');
    await press(shell, [_ctrl], LogicalKeyboardKey.keyL);
    expect(shell.connector.last('alpha.test').typed, contains('\x0c'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('keys in use are taken or left, removed, and brought back', (tester) async {
    final shell = await Shell.start(tester);
    await shell.tap('showShortcuts');
    await shell.tap('shortcut-find');
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyW);
    expect(find.textContaining('Already used for: Close the tab.'), findsOneWidget);
    await press(shell, [], LogicalKeyboardKey.escape);
    expect(shell.shows('useShortcut'), isFalse);
    expect(shell.shows('saveBar'), isFalse);

    await shell.tap('shortcut-find');
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyW);
    await shell.tap('useShortcut');
    expect(keysOf(shell, 'find', 'Ctrl+Shift+W'), findsOneWidget);
    expect(keysOf(shell, 'closeTab', 'No keys'), findsOneWidget);

    await shell.tap('restoreShortcut-closeTab');
    expect(find.textContaining('Already used for: Find in the terminal.'), findsOneWidget);
    await shell.tap('useShortcut');
    expect(keysOf(shell, 'closeTab', 'Ctrl+Shift+W'), findsOneWidget);
    expect(keysOf(shell, 'find', 'No keys'), findsOneWidget);
    await shell.tap('restoreShortcut-find');
    expect(keysOf(shell, 'find', 'Ctrl+Shift+F'), findsOneWidget);
    expect(shell.shows('saveBar'), isFalse, reason: 'everything is as it was');

    await shell.tap('shortcut-files');
    await shell.tap('removeShortcut');
    expect(canUse(shell), isTrue);
    await shell.tap('useShortcut');
    expect(keysOf(shell, 'files', 'No keys'), findsOneWidget);
    await tester.ensureVisible(shell.key('shortcutSets'));
    await shell.settle();
    await tester.tap(find.descendant(of: shell.key('shortcutSets'), matching: find.text('Tildeck')));
    await shell.settle();
    expect(keysOf(shell, 'files', 'Ctrl+Shift+O'), findsOneWidget);
    expect(shell.shows('saveBar'), isFalse);
  });

  testWidgets('a set of keys is chosen at once, and a set without any leaves them to the terminal', (tester) async {
    final shell = await Shell.start(tester);
    await shell.tap('host-alpha');
    Future<void> choose(String name) async {
      await shell.tap('showShortcuts');
      await tester.tap(find.descendant(of: shell.key('shortcutSets'), matching: find.text(name)));
      await shell.settle();
      await shell.tap('saveSettings');
      ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first)).removeCurrentSnackBar();
      await shell.tap('tab-0');
    }

    await choose('Termius');
    await press(shell, [_ctrl], LogicalKeyboardKey.keyK);
    expect(shell.shows('paletteQuery'), isTrue);
    await shell.back();
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyP);
    expect(shell.shows('paletteQuery'), isFalse);
    final reloaded = DeviceSettings.fromJson(shell.settings.value.toJson());
    expect(reloaded.shortcuts, AppShortcuts.termius);

    await choose('No keys');
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyL);
    expect(shell.vault.status, VaultStatus.unlocked);
  });

  testWidgets('paste gets Ctrl+V beside its usual keys, and one of them is removed alone', (tester) async {
    final shell = await Shell.start(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' ? {'text': 'uptime'} : null,
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await shell.tap('host-alpha');
    await shell.tap('showShortcuts');
    await shell.tap('shortcut-paste');
    await shell.tap('addShortcutKey');
    await press(shell, [_ctrl], LogicalKeyboardKey.keyV);
    expect(shell.shows('shortcutFromPrograms'), isTrue);
    await shell.tap('removeKey-Shift+Ins');
    await shell.tap('useShortcut');
    expect(keysOf(shell, 'paste', 'Ctrl+V'), findsOneWidget);
    expect(keysOf(shell, 'paste', 'Ctrl+Shift+V'), findsOneWidget);
    expect(keysOf(shell, 'paste', 'Shift+Ins'), findsNothing);
    await shell.tap('saveSettings');
    await shell.tap('tab-0');
    await press(shell, [_ctrl], LogicalKeyboardKey.keyV);
    expect(shell.connector.last('alpha.test').typed, 'uptime');
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyV);
    expect(shell.connector.last('alpha.test').typed, 'uptimeuptime');
  });

  testWidgets('the keys of the tabs are changed with any digit', (tester) async {
    final shell = await Shell.start(tester);
    for (final host in ['alpha', 'beta']) {
      await shell.tap('nav-hosts');
      await shell.tap('host-$host');
    }
    await shell.tap('showShortcuts');
    await shell.tap('shortcut-goToTab');
    await press(shell, [_ctrl], LogicalKeyboardKey.keyA);
    expect(shell.shows('shortcutRefused'), isTrue);
    await press(shell, [LogicalKeyboardKey.altLeft], LogicalKeyboardKey.digit4);
    await shell.tap('useShortcut');
    expect(keysOf(shell, 'goToTab', 'Alt+1 ... 9'), findsOneWidget);
    await shell.tap('saveSettings');
    await press(shell, [LogicalKeyboardKey.altLeft], LogicalKeyboardKey.digit1);
    expect(find.descendant(of: shell.key('shownTab'), matching: find.text('alpha')), findsOneWidget);
    expect(shell.connector.last('alpha.test').typed, isEmpty);
  });

  testWidgets('on a phone the same page changes the keys of a connected keyboard', (tester) async {
    final shell = await Shell.start(tester, size: const Size(360, 740), keyBar: true);
    await shell.tap('placeSettings');
    await tester.drag(shell.key('settings-general'), const Offset(0, -400));
    await shell.settle();
    await shell.tap('settings-shortcuts');
    expect(find.textContaining('keyboard connected to this device'), findsOneWidget);
    expect(shell.shows('shortcut-splitBeside'), isFalse, reason: 'there is no split view');
    expect(shell.shows('shortcut-localTerminal'), isFalse);
    await shell.tap('shortcut-clear');
    await press(shell, [], LogicalKeyboardKey.f9);
    expect(shell.shows('shortcutFromPrograms'), isTrue);
    await shell.tap('useShortcut');
    await shell.tap('saveSettings');
    expect(shell.settings.value.shortcuts.of(AppCommand.clear), const [KeyChord(LogicalKeyboardKey.f9)]);
    await shell.back();
    await shell.tap('placeHosts');
    await shell.tap('host-alpha');
    final alpha = shell.connector.last('alpha.test')..send('one\r\ntwo\r\n');
    await shell.settle();
    expect(shell.terminalText('alpha'), contains('one'));
    await press(shell, [], LogicalKeyboardKey.f9);
    expect(shell.terminalText('alpha'), isNot(contains('one')));
    expect(alpha.typed, isEmpty);
  });
}
