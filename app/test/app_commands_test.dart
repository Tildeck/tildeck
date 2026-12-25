import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/settings/shortcuts.dart';
import 'package:tildeck/ssh/serial.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'android_keyboard.dart';
import 'shell_harness.dart';

const _ctrl = LogicalKeyboardKey.controlLeft;
const _shift = LogicalKeyboardKey.shiftLeft;
const _alt = LogicalKeyboardKey.altLeft;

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

  Future<void> open(Shell shell, String host) async {
    await shell.tap('nav-hosts');
    await shell.tap('host-$host');
  }

  int panes(Shell shell) =>
      [for (var i = 0; i < 9; i++) shell.key('pane-$i').evaluate().length].fold(0, (sum, count) => sum + count);

  Future<void> type(Shell shell, String text) async {
    await typeWithKeyboard(shell.tester, text);
    await shell.settle();
  }

  List<String> typedIn(Shell shell, String host) => [
    for (final connection in shell.connector.opened['$host.test']!) connection.typed,
  ];

  for (final (locale, towardFirst, towardSecond) in [
    ('en', LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight),
    ('he', LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowLeft),
  ]) {
    testWidgets('a split is made and moved in from the keyboard, by the side seen, in $locale', (tester) async {
      final shell = await Shell.start(tester, size: const Size(1600, 900), locale: locale);
      await open(shell, 'alpha');
      await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyD);
      expect(panes(shell), 2);
      await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyE);
      expect(panes(shell), 3);
      expect(shell.connector.opened['alpha.test'], hasLength(3));
      await type(shell, 'c');
      await press(shell, [_ctrl, _alt], LogicalKeyboardKey.arrowUp);
      await type(shell, 'b');
      await press(shell, [_ctrl, _alt], towardFirst);
      await type(shell, 'a');
      await press(shell, [_ctrl, _alt], towardFirst);
      await type(shell, 'A');
      await press(shell, [_ctrl, _alt], towardSecond);
      await press(shell, [_ctrl, _alt], LogicalKeyboardKey.arrowDown);
      await type(shell, 'C');
      expect(typedIn(shell, 'alpha'), ['aA', 'b', 'cC']);

      await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyM);
      expect((panes(shell), shell.shows('paneList')), (1, true));
      await press(shell, [_ctrl, _alt], LogicalKeyboardKey.arrowUp);
      await type(shell, 'l');
      expect(typedIn(shell, 'alpha')[1], 'bl');
      await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyM);
      expect(panes(shell), 3);
    });
  }

  testWidgets('a pane split many times keeps every terminal wide enough to see', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    for (var i = 0; i < 5; i++) {
      await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyD);
    }
    expect([for (var i = 0; i < 6; i++) tester.getSize(shell.key('pane-$i')).width], everyElement(greaterThan(80)));
  });

  testWidgets('typing together, saving the workspace, and the side panels have keys', (tester) async {
    final shell = await Shell.start(tester, size: const Size(1600, 900));
    await open(shell, 'alpha');
    await open(shell, 'beta');
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyB);
    expect(shell.shows('useChosenTerminals'), isTrue, reason: 'which terminals is asked outside a workspace');
    await press(shell, [], LogicalKeyboardKey.escape);
    await shell.tap('splitView');
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyB);
    await type(shell, 'x');
    expect([...typedIn(shell, 'alpha'), ...typedIn(shell, 'beta')], ['x', 'x']);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyB);
    await type(shell, 'y');
    expect(typedIn(shell, 'alpha'), ['x']);

    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyG);
    await tester.enterText(shell.key('workspaceName'), 'Both');
    await shell.tap('saveWorkspaceConfirm');
    expect(shell.vault.workspaces.single.hostIds, ['beta', 'alpha']);

    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyH);
    expect(shell.shows('terminalSidePanel'), isTrue);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyH);
    expect(shell.shows('terminalSidePanel'), isFalse);
    await press(shell, [_ctrl], LogicalKeyboardKey.comma);
    expect(shell.shows('settings-general'), isTrue);
  });

  testWidgets('tabs and panes are arranged from the keyboard alone', (tester) async {
    const moved = {
      AppCommand.moveTabBack: [KeyChord.ctrlAlt(LogicalKeyboardKey.keyB)],
      AppCommand.moveTabForward: [KeyChord.ctrlAlt(LogicalKeyboardKey.keyF)],
      AppCommand.paneGrow: [KeyChord.ctrlAlt(LogicalKeyboardKey.keyG)],
      AppCommand.paneShrink: [KeyChord.ctrlAlt(LogicalKeyboardKey.keyS)],
    };
    final shell = await Shell.start(
      tester,
      size: const Size(1600, 900),
      device: const DeviceSettings(shortcuts: AppShortcuts(moved)),
    );
    Finder inTab(int tab, String name) => find.descendant(of: shell.key('tab-$tab'), matching: find.text(name));
    Future<void> choose(String name) async {
      await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyP);
      await tester.enterText(shell.key('paletteQuery'), name);
      await shell.settle();
      expect(find.descendant(of: shell.key('paletteItem-0'), matching: find.text(name)), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await shell.settle();
    }

    for (final host in ['alpha', 'beta', 'gamma']) {
      await open(shell, host);
    }
    await press(shell, [_ctrl, _alt], LogicalKeyboardKey.keyB);
    expect(inTab(1, 'gamma'), findsOneWidget);
    await press(shell, [_ctrl, _alt], LogicalKeyboardKey.keyB);
    await press(shell, [_ctrl, _alt], LogicalKeyboardKey.keyB);
    expect(inTab(0, 'gamma'), findsOneWidget, reason: 'the first tab stays first');
    await press(shell, [_ctrl, _alt], LogicalKeyboardKey.keyF);
    expect([inTab(0, 'alpha'), inTab(1, 'gamma'), inTab(2, 'beta')], everyElement(findsOneWidget));

    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyD);
    double width(int pane) => tester.getSize(shell.key('pane-$pane')).width;
    final even = width(2);
    await press(shell, [_ctrl, _alt], LogicalKeyboardKey.keyG);
    expect(width(2), greaterThan(even + 20));
    await press(shell, [_ctrl, _alt], LogicalKeyboardKey.keyS);
    expect(width(2), closeTo(even, 2));

    await choose('Rename workspace');
    await tester.enterText(shell.key('workspaceName'), 'Two');
    await shell.tap('saveWorkspaceConfirm');
    expect(inTab(1, 'Two'), findsOneWidget);
    await choose('Move to its own tab');
    expect(panes(shell), 0);
    await choose('Close the other tabs');
    if (shell.shows('confirmClose')) await shell.tap('confirmClose');
    expect((shell.shows('tab-0'), shell.shows('tab-1')), (true, false));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the sidebar button finds commands with their keys, settings pages, and snippets', (tester) async {
    final shell = await Shell.start(tester);
    shell.vault.put(const SnippetEntry(id: 's', name: 'Disk space', command: 'df -h')).ignore();
    await open(shell, 'alpha');

    Future<void> find_(String query) async {
      await shell.tap('openPalette');
      await tester.enterText(shell.key('paletteQuery'), query);
      await tester.pump();
    }

    Future<void> choose() async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await shell.settle();
    }

    Finder first(String text) => find.descendant(of: shell.key('paletteItem-0'), matching: find.text(text));

    await find_('clr trm');
    expect(first('Clear the terminal'), findsOneWidget);
    expect(first('Ctrl+Shift+K'), findsOneWidget);
    shell.connector.last('alpha.test').send('old text\r\n');
    await shell.settle();
    await choose();
    expect(shell.terminalText('alpha'), isNot(contains('old text')));

    await find_('disk');
    await choose();
    expect(typedIn(shell, 'alpha'), ['df -h\r']);

    await find_('master pass');
    await choose();
    expect(find.text('Change master password'), findsWidgets);

    await find_('disk');
    expect(shell.shows('paletteItem-0'), isFalse, reason: 'there is no terminal to run it in');
  });

  testWidgets('the arrows keep the chosen line in sight', (tester) async {
    final shell = await Shell.start(tester);
    await shell.tap('openPalette');
    for (final (steps, key) in [(12, LogicalKeyboardKey.arrowDown), (13, LogicalKeyboardKey.arrowUp)]) {
      for (var i = 0; i < steps; i++) {
        await tester.sendKeyEvent(key);
        await tester.pump();
      }
      final list = tester.getRect(find.descendant(of: find.byType(Dialog), matching: find.byType(ListView)));
      final chosen = find.byWidgetPredicate((w) => w is ListTile && w.selected);
      final row = tester.getRect(find.descendant(of: find.byType(Dialog), matching: chosen));
      expect(list.expandToInclude(row), list, reason: '$key');
    }
  });

  testWidgets('the switcher goes to the tab used before, or to one that is typed', (tester) async {
    final shell = await Shell.start(tester);
    for (final host in ['alpha', 'beta', 'gamma']) {
      await open(shell, host);
    }
    await shell.tap('tab-0');
    Finder shown(String name) => find.descendant(of: shell.key('shownTab'), matching: find.text(name));
    Future<void> choose() async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await shell.settle();
    }

    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyJ);
    expect(find.descendant(of: find.byType(Dialog), matching: find.text('alpha')), findsNothing);
    await choose();
    expect(shown('gamma'), findsOneWidget);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyJ);
    await choose();
    expect(shown('alpha'), findsOneWidget);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyJ);
    await tester.enterText(shell.key('paletteQuery'), 'bt');
    await choose();
    expect(shown('beta'), findsOneWidget);
    expect(shell.connector.opened.values.map((all) => all.length), everyElement(1));

    for (var i = 0; i < 2; i++) {
      await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
      await shell.settle();
      await shell.tap('confirmClose');
    }
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyJ);
    expect(shell.tester.any(shell.key('paletteQuery')), isTrue);
  });

  testWidgets('a local terminal opens with its key', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final shell = await Shell.start(tester);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyN);
    final target = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.target;
    expect(target.protocol, ConnectionProtocol.local);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a serial port opens from its key without a saved host', (tester) async {
    serialSupported = true;
    addTearDown(() => serialSupported = false);
    final shell = await Shell.start(tester);
    await press(shell, [_ctrl, _shift], LogicalKeyboardKey.keyU);
    await shell.tap('connect');
    expect(find.text('Required'), findsWidgets);
    await tester.enterText(shell.key('host'), 'COM7');
    await tester.enterText(shell.key('port'), '9600');
    await shell.tap('connect');
    final target = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.target;
    expect((target.protocol, target.host, target.port), (ConnectionProtocol.serial, 'COM7', 9600));
  });
}
