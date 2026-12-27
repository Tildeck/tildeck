import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/session_tab.dart';
import 'package:tildeck/ui/tab_strip.dart';
import 'package:tildeck/ui/terminal_panel.dart';

import 'golden_test.dart' show loadFonts;
import 'shell_harness.dart';

void main() {
  setUpAll(loadFonts);

  Future<Shell> start(
    WidgetTester tester,
    List<String> names, {
    Size size = const Size(1280, 800),
    String locale = 'en',
    bool? ownTitleBar,
  }) async {
    final shell = await Shell.start(
      tester,
      ownTitleBar: ownTitleBar,
      size: size,
      locale: locale,
      hosts: [for (final name in names) telnetHost(name)],
    );
    for (final name in names) {
      await shell.tap('nav-hosts');
      await shell.tap('host-$name');
    }
    return shell;
  }

  Rect area(Shell shell) => shell.tester.getRect(shell.key('tabsArea'));

  bool inSight(Shell shell, int tab) => area(shell).overlaps(shell.tester.getRect(shell.key('tab-$tab')).deflate(4));

  List<String> panes(Shell shell) => [
    for (final panel in shell.tester.widgetList<TerminalPanel>(find.byType(TerminalPanel)))
      panel.session.target.host.split('.').first,
  ];

  Future<TestGesture> lift(Shell shell, int tab) async {
    final tester = shell.tester;
    final gesture = await tester.startGesture(tester.getCenter(shell.key('tab-$tab')), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 40));
    return gesture;
  }

  for (final locale in ['en', 'he']) {
    testWidgets('tabs that do not fit are reached with the wheel, the arrows, and a list ($locale)', (tester) async {
      final names = [for (var i = 0; i < 9; i++) 'server-number-$i'];
      final shell = await start(tester, names, size: const Size(1000, 700), locale: locale);
      expect((inSight(shell, 0), inSight(shell, 8)), (false, true));
      expect(tester.widget<IconButton>(shell.key('tabsForward')).onPressed, isNull);

      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(area(shell).center);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -5000)));
      await shell.settle();
      expect((inSight(shell, 0), inSight(shell, 8)), (true, false));
      expect(tester.widget<IconButton>(shell.key('tabsBack')).onPressed, isNull);

      while (!inSight(shell, 8)) {
        await shell.tap('tabsForward');
      }
      await shell.tap('allTabs');
      await tester.enterText(shell.key('paletteQuery'), 'number-3');
      await shell.settle();
      await shell.tap('paletteItem-0');
      expect(panes(shell), ['server-number-3']);
      expect(inSight(shell, 3), isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the open tab stays in sight when the window or its buttons leave less room', (tester) async {
    final names = [for (var i = 0; i < 9; i++) 'server-number-$i'];
    final shell = await start(tester, names, size: const Size(1400, 800));
    expect(inSight(shell, 8), isTrue);
    await shell.resize(const Size(1000, 800));
    expect(inSight(shell, 8), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the arrows leave with the tabs that did not fit', (tester) async {
    final shell = await start(tester, [for (var i = 0; i < 9; i++) 'server-number-$i'], size: const Size(1000, 700));
    expect(shell.shows('allTabs'), isTrue);
    await tester.tap(shell.key('tab-8'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('tabCloseOthers');
    if (shell.shows('confirmClose')) await shell.tap('confirmClose');
    expect(shell.shows('tab-1'), isFalse);
    expect((shell.shows('tabsBack'), shell.shows('allTabs')), (false, false));
    await tester.pumpWidget(const SizedBox());
  });

  for (final (locale, size) in [
    for (final locale in ['en', 'he'])
      for (final size in const [Size(480, 400), Size(640, 720), Size(1180, 720)]) (locale, size),
  ]) {
    testWidgets('the open tab has room beside every button (${size.width.toInt()} $locale)', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final shell = await start(
          tester,
          ['alpha', 'beta', 'gamma'],
          size: Size(size.width, 800),
          locale: locale,
          ownTitleBar: true,
        );
        await shell.resize(size);
        await shell.tap('splitView');
        await shell.tap('broadcast');
        expect(tester.takeException(), isNull);
        final shown = tester.getRect(shell.key('shownTab')).intersect(area(shell));
        expect(shown.width, greaterThanOrEqualTo(120));
        await tester.pumpWidget(const SizedBox());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('tabs that fit have no arrows', (tester) async {
    final shell = await start(tester, ['alpha', 'beta']);
    expect((shell.shows('tabsBack'), shell.shows('allTabs'), shell.shows('newTab')), (false, false, true));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a tab dropped on the middle of another makes a workspace, and joins one that is open', (tester) async {
    final shell = await start(tester, ['alpha', 'beta', 'gamma']);
    var gesture = await lift(shell, 1);
    await gesture.moveTo(tester.getCenter(shell.key('tab-0')));
    await tester.pump(const Duration(milliseconds: 40));
    expect(shell.shows('tabGroupHint'), isTrue);
    await gesture.up();
    await shell.settle();
    expect(panes(shell)..sort(), ['alpha', 'beta']);

    gesture = await lift(shell, 1);
    await gesture.moveTo(tester.getCenter(shell.key('tab-0')));
    await gesture.up();
    await shell.settle();
    expect(panes(shell)..sort(), ['alpha', 'beta', 'gamma']);
    expect(tester.widget<TabStrip>(find.byType(TabStrip)).tabs.single, isA<WorkspaceTab>());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a tab or a file held over another tab opens it', (tester) async {
    final shell = await start(tester, ['alpha', 'beta', 'gamma']);
    expect(panes(shell), ['gamma']);
    final gesture = await lift(shell, 2);
    await gesture.moveTo(tester.getCenter(shell.key('tab-0')));
    await tester.pump(const Duration(milliseconds: 40));
    expect(panes(shell), ['gamma']);
    await tester.pump(const Duration(milliseconds: 500));
    await shell.settle(2);
    expect(panes(shell), ['alpha']);
    final content = tester.getRect(shell.key('content'));
    await gesture.moveTo(content.centerRight - const Offset(20, 0));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.up();
    await shell.settle();
    expect(panes(shell)..sort(), ['alpha', 'gamma']);

    Future<void> file(String method) async {
      final at = tester.getCenter(shell.key('tab-1'));
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, [at.dx, at.dy])),
        (_) {},
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    await file('entered');
    await file('updated');
    expect(panes(shell), hasLength(2));
    await tester.pump(const Duration(milliseconds: 500));
    await shell.settle(2);
    expect(panes(shell), ['beta']);
    await file('exited');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('another host is opened beside a terminal, and hosts join an open workspace', (tester) async {
    final shell = await start(tester, ['alpha', 'beta']);
    await tester.longPress(shell.key('tab-0'));
    await shell.settle();
    await shell.tap('tabAddHost');
    await tester.enterText(shell.key('paletteQuery'), 'beta');
    await shell.settle();
    await shell.tap('paletteItem-0');
    expect(panes(shell)..sort(), ['alpha', 'beta']);
    expect(shell.connector.opened['beta.test'], hasLength(2));

    await shell.tap('nav-hosts');
    Future<void> choose(String workspace) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await shell.tap('host-alpha');
      await shell.tap('host-beta');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await shell.tap('openSideBySide');
      await shell.tap(workspace);
      await shell.settle();
    }

    await choose('intoWorkspace-0');
    expect(panes(shell), hasLength(4));
    await shell.tap('nav-hosts');
    expect(shell.shows('openSideBySide'), isFalse, reason: 'the choice was used');
    await choose('newWorkspace');
    expect(panes(shell), hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });
}
