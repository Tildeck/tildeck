import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> chooseOnServer(WidgetTester tester, String choice, {String address = 'https://sync.example.test'}) async {
  Finder key(String key) => find.byKey(ValueKey(key));
  await tester.enterText(key('syncAddress'), address);
  await tester.ensureVisible(key('connectContinue'));
  await tester.tap(key('connectContinue'));
  for (var i = 0; i < 200 && key(choice).evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.tap(key(choice));
  await tester.pumpAndSettle();
}
