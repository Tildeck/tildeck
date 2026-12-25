import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_shell.dart';
import 'test_secrets.dart';

const _on = TerminalOptions(inputLine: true);

void main() {
  final field = find.byKey(const Key('inputLineField'));
  final aside = find.byKey(const Key('inputLineAside'));

  String held(WidgetTester tester) => tester.widget<TextField>(field).controller!.text;

  Future<void> settle(WidgetTester tester) => tester.pump(const Duration(milliseconds: 200));

  Future<FakeShell> open(WidgetTester tester, {TerminalOptions options = _on, bool phone = false}) async {
    final shell = FakeShell();
    await showPanel(tester, shell, options: options, phone: phone);
    await settle(tester);
    await tester.pump();
    shell.forget();
    return shell;
  }

  testWidgets('is there only when it was turned on', (tester) async {
    await open(tester, options: TerminalOptions.of(const PreferencesEntry()));
    expect(find.byKey(const Key('inputLine')), findsNothing);
  });

  testWidgets('holds what is typed until Enter, and then waits for the next prompt', (tester) async {
    final shell = await open(tester);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(field, 'uptime');
    await settle(tester);
    expect(shell.sent, isEmpty);
    final height = tester.getSize(find.byKey(const Key('inputLine'))).height;
    await press(tester, LogicalKeyboardKey.enter);
    expect(shell.sent, 'uptime\r');
    expect(field, findsNothing);
    expect(tester.getSize(find.byKey(const Key('inputLine'))).height, height, reason: 'the terminal keeps its rows');
    await settle(tester);
    expect(held(tester), isEmpty);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(shell.session.commands, ['uptime']);
  });

  testWidgets('is gone at a question of the server, and never holds a password', (tester) async {
    final shell = await open(tester);
    shell.echoes = false;
    await tester.enterText(field, 'sudo id');
    await press(tester, LogicalKeyboardKey.enter);
    await settle(tester);
    expect(field, findsNothing, reason: 'no answer yet: a password typed ahead goes to the server');
    for (final question in ['[sudo] password for ops: ', 'Enter PIN: ', 'Verification code\uff1a', '45%', '']) {
      shell.print('\r\n$question');
      await settle(tester);
      expect(field, findsNothing, reason: question);
      expect(aside, findsOneWidget, reason: question);
    }
    shell.print('\r\n${shell.prompt}');
    await settle(tester);
    final secret = testSecret();
    await tester.enterText(field, secret);
    shell.print('\r\nPassword: ');
    await settle(tester);
    expect(field, findsNothing);
    shell.print('\r\n${shell.prompt}');
    await settle(tester);
    expect(held(tester) == secret, isFalse);
  });

  testWidgets('makes place for a full-screen program, and is back after it', (tester) async {
    final shell = await open(tester);
    shell.print('\x1b[?1049h');
    await settle(tester);
    expect(find.byKey(const Key('inputLine')), findsNothing);
    await press(tester, LogicalKeyboardKey.escape);
    expect(shell.sent, '\x1b');
    shell.print('\x1b[?1049l');
    await settle(tester);
    expect(find.byKey(const Key('inputLine')), findsOneWidget);
  });

  testWidgets('suggests from this device, and choosing only fills the line', (tester) async {
    final shell = await open(tester);
    shell.session.history = ['docker compose up -d', 'docker compose down'];
    await tester.enterText(field, 'docker compose');
    await tester.pump();
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(held(tester), 'docker compose down');
    expect(shell.sent, isEmpty);
  });

  testWidgets('the arrows bring earlier commands back', (tester) async {
    final shell = await open(tester);
    shell.session.history = ['first', 'second'];
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(held(tester), 'second');
    await press(tester, LogicalKeyboardKey.escape);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(held(tester), 'first');
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(held(tester), isEmpty);
  });

  testWidgets('Tab hands the line to the shell, and Ctrl+C drops it', (tester) async {
    final shell = await open(tester);
    await tester.enterText(field, 'cat /etc/ho');
    await press(tester, LogicalKeyboardKey.tab);
    expect(shell.sent, 'cat /etc/ho\t');
    await settle(tester);
    expect(field, findsNothing);
    await press(tester, LogicalKeyboardKey.enter);
    await settle(tester);
    shell.forget();
    await tester.enterText(field, 'rm -r x');
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(shell.sent, '\x03');
    expect(field.evaluate().isEmpty || held(tester).isEmpty, isTrue);
  });

  testWidgets('several pasted lines are asked about before they run', (tester) async {
    final shell = await open(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' ? {'text': 'ls\r\nid\n'} : null,
    );
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    await tester.pump();
    expect(held(tester), 'ls\nid\n');
    await press(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(shell.sent, isEmpty);
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(shell.sent, 'ls\rid\r');
  });

  testWidgets('the keys above the keyboard write in it too', (tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    addTearDown(tester.view.reset);
    final shell = await open(tester, phone: true);
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, 'ls');
    shell.session.modifiers.tapCtrl();
    await tester.enterText(field, 'lsu');
    await tester.pump();
    expect(held(tester), isEmpty, reason: 'Ctrl+U clears the line');
    expect(shell.session.modifiers.take(), (ctrl: false, alt: false));
    await tester.enterText(field, 'ls');
    shell.session.modifiers.tapCtrl();
    await tester.enterText(field, 'lsz');
    await tester.pump();
    expect((held(tester), shell.sent), ('ls', '\x1a'));
  });
}
