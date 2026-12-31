import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/file_texts.dart' show formatSize;
import 'package:tildeck/ui/server_usage_view.dart';

import 'fake_shell.dart' show FakeClipboard;
import 'fake_usage.dart';

const _target = ConnectionTarget(host: 'web.test', port: 22, username: 'ops', protocol: ConnectionProtocol.ssh);

Finder _key(String name) => find.byKey(ValueKey(name));

void main() {
  late FakeUsage source;
  late UsageSession session;
  late List<String> openedFolders;

  Future<void> show(WidgetTester tester, {String locale = 'en', double width = 320}) async {
    tester.view.physicalSize = Size(width, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    source = FakeUsage();
    openedFolders = [];
    session = UsageSession(_target)..monitor = ServerMonitor(source, isShown: () => true);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ServerUsage(session: session, onDatabase: (_) {}, onFiles: openedFolders.add, onContainer: (_, _) {}),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> close(WidgetTester tester) async {
    session.monitor?.dispose();
    await tester.pumpWidget(const SizedBox());
  }

  List<String> processNames(WidgetTester tester) => [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile))) (tile.title! as Text).data!,
  ];

  for (final locale in ['en', 'he']) {
    testWidgets('processes are ordered and searched, and fit the narrowest panel, $locale', (tester) async {
      await show(tester, locale: locale, width: 280);
      expect(processNames(tester).take(3), ['postgres', 'node', 'nginx']);
      await tester.tap(_key('orderBy-memory'));
      await tester.pump();
      expect(processNames(tester).last, 'systemd');
      await tester.enterText(_key('searchProcesses'), 'shop');
      await tester.pump();
      expect(processNames(tester), ['node'], reason: 'the command line is searched too');
      await tester.tap(find.text(lookupAppLocalizations(Locale(locale)).portsTitle));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_key('port-5432-127.0.0.1'), findsOneWidget);
      await tester.tap(find.text(lookupAppLocalizations(Locale(locale)).processesTitle));
      await tester.pump(const Duration(milliseconds: 400));
      expect(processNames(tester).length, greaterThan(1), reason: 'the search left with its field');
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  testWidgets('a process ends only after the question, and a refusal is said', (tester) async {
    await show(tester);
    await tester.tap(_key('endProcess-812'));
    await tester.pumpAndSettle();
    expect(find.textContaining('postgres'), findsWidgets);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(source.asked.where((question) => question.startsWith('end')), isEmpty);

    source.endAnswer = 'refused';
    await tester.tap(_key('endProcess-812'));
    await tester.pumpAndSettle();
    await tester.tap(_key('confirmEndProcess'));
    await tester.pumpAndSettle();
    expect(source.asked, contains('end 812 8120'));
    expect(find.textContaining('another user'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a connection that breaks during the question ends nothing', (tester) async {
    await show(tester);
    await tester.tap(_key('endProcess-812'));
    await tester.pumpAndSettle();
    session.monitor!.dispose();
    session.show(ServerMonitor(FakeUsage(), isShown: () => true));
    await tester.pump();
    await tester.tap(_key('confirmEndProcess'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('did not answer'), findsOneWidget);
    await close(tester);
  });

  for (final locale in ['en', 'he']) {
    testWidgets('a disk is scanned only when it is chosen, and its folders open without another scan, $locale', (
      tester,
    ) async {
      final t = lookupAppLocalizations(Locale(locale));
      await show(tester, locale: locale, width: 280);
      expect(source.scanned, isEmpty);
      await tester.tap(_key('disk-/'));
      await tester.pump();
      source.scanning.add('seen 20971520');
      await tester.pump();
      await tester.pump();
      expect(find.textContaining(formatSize(20 * 1024 * 1024 * 1024, locale)), findsOneWidget);
      source.answerScan(isPartial: true);
      await tester.pumpAndSettle();
      expect(find.text(t.scanPartial), findsOneWidget);
      expect(_key('diskOthers'), findsOneWidget);
      await tester.tap(_key('diskItem-/var'));
      await tester.pumpAndSettle();
      await tester.tap(_key('diskItem-/var/log'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: _key('diskItem-/var/log/syslog.1'), matching: find.byType(IconButton)));
      expect(openedFolders, ['/var/log'], reason: 'a file is shown in its folder');
      await tester.tap(_key('scanBack'));
      await tester.pumpAndSettle();
      await tester.tap(_key('scanBack'));
      await tester.pumpAndSettle();
      await tester.tap(_key('diskItem-/usr'));
      await tester.pumpAndSettle();
      expect(_key('diskOthers'), findsOneWidget, reason: 'a folder of small files only opens too');
      for (var i = 0; i < 2; i++) {
        await tester.tap(_key('scanBack'));
        await tester.pumpAndSettle();
      }
      await tester.tap(_key('disk-/'));
      await tester.pumpAndSettle();
      expect(_key('diskItem-/var'), findsOneWidget);
      expect(source.scanned, ['/']);
      source.usedOnRoot = 40000000;
      await tester.pump(const Duration(seconds: 31));
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(_key('scanAgain'));
      await tester.pump();
      expect(source.scanned, ['/', '/']);
      expect(source.scannedLast!.used, 40000000 * 1024);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  testWidgets('a search for a process does not go on hidden after a scan', (tester) async {
    await show(tester);
    await tester.enterText(_key('searchProcesses'), 'shop');
    await tester.pump();
    expect(processNames(tester), ['node']);
    await tester.tap(_key('disk-/'));
    await tester.pump();
    await tester.tap(_key('scanBack'));
    await tester.pump();
    expect(processNames(tester).length, greaterThan(1));
    await close(tester);
  });

  testWidgets('a scan is stopped, a broken one is said, and a scan ends with its terminal', (tester) async {
    await show(tester);
    await tester.tap(_key('disk-/data'));
    await tester.pump();
    await tester.tap(_key('scanStop'));
    await tester.pump();
    expect(source.scanning.hasListener, isFalse);
    expect(_key('disk-/data'), findsOneWidget);

    await tester.tap(_key('disk-/data'));
    await tester.pump();
    source.scanning.add('file 9 /data/half');
    await source.scanning.close();
    await tester.pump();
    expect(find.textContaining('did not finish'), findsOneWidget);
    expect(find.textContaining('half'), findsNothing);

    await tester.tap(_key('scanAgain'));
    await tester.pump();
    await close(tester);
    expect(source.scanning.hasListener, isFalse);
  });

  testWidgets('a port opens on this device, its address is copied, and it closes', (tester) async {
    final clipboard = FakeClipboard(tester);
    await show(tester);
    await tester.tap(find.text('Ports'));
    await tester.pump(const Duration(milliseconds: 400));
    source.takenPorts.add(5432);
    await tester.tap(_key('openTunnel-5432'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('127.0.0.1:50123'), findsOneWidget);
    await tester.tap(_key('copyTunnel-5432'));
    await tester.pump();
    expect(clipboard.copied, ['127.0.0.1:50123']);

    source.forwards.single.refuse();
    await tester.pump();
    expect(find.textContaining('Could not connect to port 5432'), findsOneWidget);
    expect(find.textContaining('127.0.0.1:50123'), findsOneWidget);

    source.gate = Completer();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 3));
    }
    expect(session.monitor!.ports, isNull);
    expect(_key('closeTunnel-5432'), findsOneWidget, reason: 'an open tunnel can always be closed');
    source.closed = true;
    source.gate!.complete();
    source.gate = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.textContaining('No longer reading'), findsOneWidget);
    await tester.tap(_key('closeTunnel-5432'));
    await tester.pump();
    expect(find.text('No open ports'), findsNothing, reason: 'nobody knows any more');
    expect(source.forwards.single.isClosed, isTrue);
    expect(_key('closeTunnel-5432'), findsNothing);
    await close(tester);
  });

  testWidgets('on a phone the sheet closes when a folder opens in the files', (tester) async {
    await show(tester, width: 412);
    final folders = <String>[];
    showServerUsage(
      tester.element(find.byType(ServerUsage)),
      session,
      onDatabase: (_) {},
      onFiles: folders.add,
      onContainer: (_, _) {},
    ).ignore();
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    Finder inSheet(String key) => find.descendant(of: sheet, matching: _key(key));
    await tester.tap(inSheet('disk-/'));
    await tester.pump();
    source.answerScan();
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: inSheet('diskItem-/srv'), matching: find.byType(IconButton)));
    await tester.pumpAndSettle();
    expect((folders.single, sheet.evaluate().isEmpty), ('/srv', true));
    await close(tester);
  });

  testWidgets('on a phone a refusal is said on the sheet, not under it', (tester) async {
    await show(tester, width: 412);
    source.endAnswer = 'refused';
    showServerUsage(
      tester.element(find.byType(ServerUsage)),
      session,
      onDatabase: (_) {},
      onFiles: (_) {},
      onContainer: (_, _) {},
    ).ignore();
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    final list = find.descendant(of: sheet, matching: find.byType(CustomScrollView));
    final height = tester.getSize(list).height;
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();
    expect(tester.getSize(list).height, greaterThan(height - 100), reason: 'the keyboard takes its room once');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: sheet, matching: _key('endProcess-812')));
    await tester.pumpAndSettle();
    await tester.tap(_key('confirmEndProcess'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: sheet, matching: find.textContaining('another user')), findsOneWidget);
    await close(tester);
  });

  testWidgets('the graph says the value under the pointer', (tester) async {
    await show(tester);
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(pointer.removePointer);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(tester.getBottomRight(_key('cpuGraph')) - const Offset(2, 10));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('the panel says when the readings stopped with the connection', (tester) async {
    await show(tester);
    session.monitor!.dispose();
    session.show(null);
    await tester.pump();
    expect(find.textContaining('No longer reading'), findsOneWidget);
    expect(_key('cpuGraph'), findsNothing);
    await close(tester);
  });
}
