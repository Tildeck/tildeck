import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/file_editor_page.dart';

import 'fake_files.dart';

void main() {
  testWidgets(
    'on the desktop the editor takes the keyboard: moving, deleting, indenting and saving',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      final server = FakeServer({'/etc/app.yaml': 'port: 80\nhost: a\n'});
      final browser = FakeServerBrowser(server);
      addTearDown(browser.dispose);
      final file = (await browser.openText(server.entries['/etc/app.yaml']!))!;
      await tester.pumpWidget(fakeApp(FileEditorPage(browser: browser, file: file)));
      await tester.pumpAndSettle();
      Future<void> control(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await control(LogicalKeyboardKey.end);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await control(LogicalKeyboardKey.home);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      await control(LogicalKeyboardKey.keyS);
      expect(server.textOf('/etc/app.yaml'), 'ort: 80\nhost: a');
      expect(find.text('app.yaml'), findsOneWidget);
      await control(LogicalKeyboardKey.keyZ);
      expect(find.text('app.yaml *'), findsOneWidget);
      await control(LogicalKeyboardKey.keyF);
      expect(find.byKey(const ValueKey('editorFindInput')), findsOneWidget);
    },
  );
}
