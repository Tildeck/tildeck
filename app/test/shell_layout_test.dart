import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ui/desktop_sidebar.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/ui/terminal_side_panel.dart';

import 'golden_test.dart' show loadFonts;
import 'shell_harness.dart';

void main() {
  setUpAll(loadFonts);

  Future<void> onWindows(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<void> keys(Shell shell, LogicalKeyboardKey key, {bool shift = true}) async {
    await shell.tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await shell.tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await shell.tester.sendKeyEvent(key);
    if (shift) await shell.tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await shell.tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await shell.settle();
  }

  testWidgets('a narrow Windows window keeps the tabs, the splits, and the sidebar as icons', (tester) async {
    await onWindows(() async {
      final shell = await Shell.start(tester, size: const Size(640, 720));
      expect(shell.shows('nav-hosts'), isTrue);
      expect(shell.shows('placeConnections'), isFalse);
      expect(tester.getSize(find.byType(DesktopSidebar)).width, DesktopSidebar.railWidth);
      await shell.tap('host-alpha');
      expect(tester.getSize(find.byType(TerminalPanel)).width, 640 - DesktopSidebar.railWidth);
      await shell.resize(const Size(480, 400));
      expect(shell.shows('nav-hosts'), isTrue);
      expect(find.byType(TerminalPanel), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('the settings can be read in a narrow Windows window', (tester) async {
    await onWindows(() async {
      final shell = await Shell.start(tester, size: const Size(480, 400));
      await keys(shell, LogicalKeyboardKey.comma, shift: false);
      expect(tester.getSize(find.text('Light')).height, lessThan(30));
      for (final category in SettingsCategory.values) {
        await shell.tap('settings-${category.name}');
        expect(tester.takeException(), isNull, reason: category.name);
      }
      expect(find.text('About'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a tablet held upright gets the desktop layout, and a phone on its side does not', (tester) async {
    final shell = await Shell.start(tester, size: const Size(600, 960));
    expect(shell.shows('nav-hosts'), isTrue);
    await shell.resize(const Size(915, 412));
    expect(shell.shows('nav-hosts'), isFalse);
    expect(shell.shows('placeConnections'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('nothing of the desktop layout is under the bars of the system', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 40, bottom: 48, right: 30);
    final shell = await Shell.start(tester, size: const Size(840, 700));
    await shell.tap('host-alpha');
    final terminal = tester.getRect(find.byType(TerminalPanel));
    expect(terminal.bottom, lessThanOrEqualTo(700 - 48));
    expect(terminal.right, lessThanOrEqualTo(840 - 30));
    expect(tester.getRect(shell.key('tab-0')).top, greaterThanOrEqualTo(40));
    expect(tester.getRect(shell.key('toggleSidebar')).top, greaterThanOrEqualTo(40));
    expect(tester.getRect(shell.key('lockVault')).bottom, lessThanOrEqualTo(700 - 48));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the sidebar is collapsed with a button or a shortcut, and stays that way', (tester) async {
    final shell = await Shell.start(tester);
    double width() => tester.getSize(find.byType(DesktopSidebar)).width;
    expect(width(), DesktopSidebar.width);
    await shell.tap('toggleSidebar');
    expect((width(), shell.settings.value.sidebarCollapsed), (DesktopSidebar.railWidth, true));
    await shell.tap('nav-keys');
    expect(find.text('Keys'), findsWidgets);
    await keys(shell, LogicalKeyboardKey.keyY);
    expect((width(), shell.settings.value.sidebarCollapsed), (DesktopSidebar.width, false));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('in a narrow window the sidebar opens over the page and closes with the choice', (tester) async {
    final shell = await Shell.start(tester, size: const Size(800, 700));
    await shell.tap('toggleSidebar');
    expect(find.byType(DesktopSidebar), findsNWidgets(2));
    expect(shell.settings.value.sidebarCollapsed, isFalse);
    await tester.tap(shell.key('nav-snippets').last);
    await shell.settle();
    expect(find.byType(DesktopSidebar), findsOneWidget);
    expect(find.text('Snippets'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the side panel is as wide as it was dragged, and lies over a terminal that has no room beside it', (
    tester,
  ) async {
    final shell = await Shell.start(tester);
    await shell.tap('host-alpha');
    await shell.tap('openSnippetPicker');
    double panel() => tester.getSize(find.byType(TerminalSidePanel)).width;
    double terminal() => tester.getSize(find.byType(TerminalPanel)).width;
    expect(panel(), DeviceSettings.usualSidePanelWidth);
    expect(terminal(), 1280 - DesktopSidebar.width - panel());
    await tester.drag(shell.key('sidePanelEdge'), const Offset(-120, 0));
    await shell.settle();
    expect(panel(), greaterThan(DeviceSettings.usualSidePanelWidth + 60));
    expect(shell.settings.value.sidePanelWidth, panel());
    expect(terminal(), 1280 - DesktopSidebar.width - panel());

    await shell.resize(const Size(700, 700));
    expect(terminal(), 700 - DesktopSidebar.railWidth);
    expect(panel(), lessThanOrEqualTo(700 - 2 * DesktopSidebar.railWidth));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (locale, wider) in [('en', -1.0), ('he', 1.0)]) {
    testWidgets('the edge of the side panel stays under the mouse ($locale)', (tester) async {
      final shell = await Shell.start(tester, locale: locale);
      await shell.tap('host-alpha');
      await shell.tap('openSnippetPicker');
      final edge = tester.getCenter(shell.key('sidePanelEdge'));
      final mouse = await tester.startGesture(edge, kind: PointerDeviceKind.mouse);
      await mouse.moveBy(Offset(wider * 40, 0));
      await tester.pump();
      final before = tester.getCenter(shell.key('sidePanelEdge')).dx;
      for (var i = 0; i < 5; i++) {
        await mouse.moveBy(Offset(wider * 10, 0));
      }
      await tester.pump();
      expect(tester.getCenter(shell.key('sidePanelEdge')).dx, before + wider * 50);
      await mouse.up();
      await shell.settle();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the keypad opens beside the terminal where there is room, and types', (tester) async {
    final shell = await Shell.start(tester, keyBar: true);
    await shell.tap('host-alpha');
    final height = tester.getSize(find.byType(TerminalPanel)).height;
    await shell.tap('keypadToggle');
    expect(find.descendant(of: find.byType(TerminalSidePanel), matching: shell.key('keypad')), findsOneWidget);
    expect(tester.getSize(find.byType(TerminalPanel)).height, height);
    await shell.tap('keypad-symbols');
    final before = shell.connector.last('alpha.test').typed;
    await tester.tap(find.descendant(of: shell.key('keypad'), matching: find.text('~')).first);
    await shell.settle();
    expect(shell.connector.last('alpha.test').typed, '$before~');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unsaved settings wait while another section is visited', (tester) async {
    final shell = await Shell.start(tester);
    await shell.tap('nav-settings');
    await tester.tap(find.text('Dark'));
    await shell.settle();
    await shell.tap('nav-hosts');
    expect(shell.shows('saveBar'), isFalse);
    await shell.tap('toggleSidebar');
    await shell.tap('nav-settings');
    expect(shell.shows('saveBar'), isTrue);
    await shell.tap('saveSettings');
    await shell.until(() => shell.settings.value.themeMode == ThemeMode.dark, 'the settings to be saved');
    expect(shell.settings.value.sidebarCollapsed, isTrue, reason: 'changed outside the page while it was edited');
    await tester.pumpWidget(const SizedBox());
  });
}
