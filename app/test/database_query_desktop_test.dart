import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'databases_support.dart';

void main() {
  testWidgets('Ctrl+Enter runs, and Stop stops', (tester) async {
    final shown = ShownDatabases(tester);
    await shown.show();
    await shown.open();
    final gate = Completer<void>();
    shown.server.onOpen = (database) => database.gate = gate;
    await shown.type('SELECT pg_sleep(60)');
    await tester.tap(key('sqlText'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 300));
    expect(shown.server.open.last.ran, ['SELECT pg_sleep(60)']);
    expect(shown.databases.open!.sql, 'SELECT pg_sleep(60)', reason: 'the key adds no line');
    await shown.tap('stopQuery');
    expect(shown.server.open.last.stops, 1);
    expect(key('runQuery'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
