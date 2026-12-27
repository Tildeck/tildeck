import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/window_frame.dart';

import 'golden_test.dart' show loadFonts;
import 'shell_harness.dart';

void main() {
  setUpAll(loadFonts);

  const channel = MethodChannel('tildeck/window');
  late List<MethodCall> calls;

  setUp(() => calls = []);

  List<String> asked() => [
    for (final call in calls)
      if (call.method != 'placeMaximizeButton' && call.method != 'reportMaximized') call.method,
  ];

  Future<Shell> start(WidgetTester tester, {String locale = 'en', int terminals = 1}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final shell = await Shell.start(tester, locale: locale, ownTitleBar: true);
    for (final name in ['alpha', 'beta', 'gamma'].take(terminals)) {
      await shell.tap('nav-hosts');
      await shell.tap('host-$name');
    }
    return shell;
  }

  Future<void> dragFrom(WidgetTester tester, Offset at) async {
    final gesture = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 20));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> fromWindows(WidgetTester tester, String method, Object arguments) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
    await tester.pump();
  }

  bool menuIsOpen(WidgetTester tester) => find.byWidgetPredicate((w) => w is PopupMenuEntry).evaluate().isNotEmpty;

  for (final (locale, left) in [('en', false), ('he', true)]) {
    testWidgets('the window buttons are at the end of the bar, clear of the tabs ($locale)', (tester) async {
      final shell = await start(tester, locale: locale, terminals: 3);
      final close = tester.getRect(shell.key('closeWindow'));
      final minimize = tester.getRect(shell.key('minimizeWindow'));
      expect(left ? close.left : close.right, left ? 0 : 1280);
      expect(close.top, 0);
      expect(minimize.overlaps(tester.getRect(shell.key('newTab'))), isFalse);
      expect(tester.getRect(shell.key('shownTab')).top, lessThan(WindowFrame.titleBarHeight));

      final maximize = tester.getRect(shell.key('maximizeWindow'));
      final placed = calls.lastWhere((call) => call.method == 'placeMaximizeButton').arguments as Int32List;
      expect(placed, [maximize.left, maximize.top, maximize.right, maximize.bottom]);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the window buttons ask Windows, also over a dialog and on the lock screen', (tester) async {
    final shell = await start(tester, terminals: 0);
    await shell.tap('minimizeWindow');
    await shell.tap('maximizeWindow');
    await shell.tap('openPalette');
    await shell.tap('closeWindow');
    expect(asked(), ['minimize', 'toggleMaximized', 'close']);

    calls.clear();
    await shell.lock();
    await shell.tap('closeWindow');
    await dragFrom(tester, const Offset(600, 20));
    expect(asked(), ['close', 'startDrag']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the free part of the bar moves the window, and a tab or a button does not', (tester) async {
    final shell = await start(tester);
    await dragFrom(tester, const Offset(900, 20));
    await dragFrom(tester, const Offset(100, 6));
    await dragFrom(tester, Offset(tester.getRect(shell.key('minimizeWindow')).left - 4, 20));
    expect(asked(), ['startDrag', 'startDrag', 'startDrag']);

    calls.clear();
    await dragFrom(tester, tester.getCenter(shell.key('tab-0')));
    await dragFrom(tester, tester.getCenter(shell.key('openCommands')));
    await shell.tap('toggleSidebar');
    await shell.tap('newTab');
    expect(asked(), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a click on the bar or on a tab closes an open menu', (tester) async {
    final shell = await start(tester, terminals: 2);
    for (final at in [const Offset(900, 20), tester.getCenter(shell.key('tab-0'))]) {
      await tester.tapAt(tester.getCenter(shell.key('tab-1')), buttons: kSecondaryButton);
      await shell.settle();
      expect(menuIsOpen(tester), isTrue);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await shell.settle();
      expect(menuIsOpen(tester), isFalse);
    }
    expect(asked(), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a double click changes the size of the window, and a right click opens its menu', (tester) async {
    await start(tester);
    const free = Offset(900, 20);
    await tester.tapAt(free);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(free);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tapAt(free, buttons: kSecondaryButton);
    await tester.pump(const Duration(milliseconds: 400));
    expect(asked(), ['toggleMaximized', 'showSystemMenu']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the middle button says restore while the window is maximized', (tester) async {
    await start(tester);
    expect(find.bySemanticsLabel('Maximize'), findsOneWidget);
    await fromWindows(tester, 'maximized', true);
    expect(find.bySemanticsLabel('Restore'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'in a narrow window the tabs have a row of their own under the window buttons',
    (tester) async {
      final shell = await start(tester);
      expect(tester.getRect(shell.key('shownTab')).top, lessThan(WindowFrame.titleBarHeight));
      await shell.resize(const Size(480, 400));
      expect(tester.getRect(shell.key('shownTab')).top, greaterThanOrEqualTo(WindowFrame.titleBarHeight));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('without the bar the pages start at the top as before', (tester) async {
    final shell = await Shell.start(tester);
    expect(shell.shows('closeWindow'), isFalse);
    expect(shell.shows('titleBar'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
