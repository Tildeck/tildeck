import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/key_bar_layout.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/ui/password_picker.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_shell.dart';
import 'test_secrets.dart';

const _on = TerminalOptions(inputLine: true);

void main() {
  final field = find.byKey(const Key('inputLineField'));
  final aside = find.byKey(const Key('inputLineAside'));

  String held(WidgetTester tester) => tester.widget<TextField>(field).controller!.text;

  Future<void> settle(WidgetTester tester) => tester.pump(const Duration(milliseconds: 200));

  Future<FakeShell> open(
    WidgetTester tester, {
    TerminalOptions options = _on,
    bool phone = false,
    List<String> Function()? savedCommands,
  }) async {
    final shell = FakeShell();
    await showPanel(tester, shell, options: options, phone: phone, savedCommands: savedCommands);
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

  testWidgets('the same command comes back once, and then the text that was there', (tester) async {
    final shell = await open(tester, savedCommands: () => ['pwd', 'ls', 'df']);
    shell.session.commands.addAll(['ls', 'pwd']);
    await tester.enterText(field, 'half a com');
    final seen = <String>[];
    for (var i = 0; i < 3; i++) {
      await press(tester, LogicalKeyboardKey.arrowUp);
      seen.add(held(tester));
      await press(tester, LogicalKeyboardKey.escape);
    }
    expect(seen, ['pwd', 'ls', 'df']);
    for (var i = 0; i < 3; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.escape);
    }
    expect(held(tester), 'half a com');
  });

  testWidgets('is back after Ctrl+L and Ctrl+C, also with the keys of fish', (tester) async {
    final shell = await open(tester);
    shell.echoes = false;
    for (final asked in ['', '\x1b[>5u']) {
      shell.print(asked);
      await tester.pump();
      for (final (key, screen) in [(LogicalKeyboardKey.keyL, '\x1b[H\x1b[2J'), (LogicalKeyboardKey.keyC, '^C\r\n')]) {
        await tester.enterText(field, 'half');
        await press(tester, key, ctrl: true);
        final keeps = key == LogicalKeyboardKey.keyL;
        expect(held(tester), keeps ? 'half' : '', reason: '$key after $asked');
        shell.print('$screen${shell.prompt}');
        await settle(tester);
        await tester.pump();
        expect(field, findsOneWidget, reason: '$key after $asked');
      }
    }
  });

  testWidgets('text that the app types joins the text in the line, and a password follows it in the shell', (
    tester,
  ) async {
    final shell = await open(tester);
    await tester.enterText(field, 'cat ');
    shell.session.pasteHere('/tmp/a.png');
    await settle(tester);
    expect((held(tester), shell.sent), ('cat /tmp/a.png', ''));
    shell.session.complete('uptime');
    await settle(tester);
    expect((held(tester), shell.sent), ('uptime', ''), reason: 'a command from the history takes its place');
    shell.session.complete('upti\x0fme\x1b[A\x7f\x9b');
    await settle(tester);
    expect((held(tester), shell.sent), ('uptime[A', ''), reason: 'keys hidden in a command are left out');

    final secret = testSecret();
    await tester.enterText(field, 'mysql -p');
    shell.session.typePassword(secret);
    expect(shell.sent == 'mysql -p$secret', isTrue);
  });

  testWidgets('several lines stay in the line until they are sent', (tester) async {
    final shell = FakeShell(password: testSecret());
    await showPanel(tester, shell, options: _on);
    await settle(tester);
    await tester.pump();
    shell.forget();
    const lines = 'cd /srv\nrm -r x';
    await tester.enterText(field, lines);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    shell.session.typePassword(testSecret());
    await settle(tester);
    expect((held(tester), shell.sent.isEmpty), (lines, true));

    choosePassword(tester.element(field), shell.session, const []);
    await tester.pumpAndSettle();
    expect(find.textContaining('holds several commands'), findsOneWidget);

    shell.session
      ..pasteHere(' /tmp/a')
      ..paste(' b');
    await settle(tester);
    expect((held(tester), shell.sent.isEmpty), ('$lines /tmp/a b', true));
  });

  testWidgets('what joins the line while several lines are asked about is not sent with them', (tester) async {
    final shell = await open(tester);
    await tester.enterText(field, 'ls\nid');
    await press(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    shell.session.pasteHere(' /tmp/a');
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect((held(tester), shell.sent), ('ls\nid /tmp/a', ''));
  });

  testWidgets('what the app adds while the keyboard of the phone is closed is sent by Enter of the keypad', (
    tester,
  ) async {
    final shell = await open(tester, phone: true);
    void keypad(String key) => shell.session.panel!.press(BarKey.parse(key)!);
    shell.session.pasteHere('ls /tmp');
    await tester.pump();
    keypad('text:/');
    await tester.pump();
    expect((held(tester), shell.sent), ('ls /tmp/', ''));
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse, reason: 'the keyboard stays closed');
    keypad('enter');
    await tester.pump();
    expect(shell.sent, 'ls /tmp/\r');
  });

  testWidgets('a paste from a keyboard that is attached to the phone is sent by its Enter', (tester) async {
    FakeClipboard(tester).text = 'uptime';
    final shell = await open(tester, phone: true);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    await tester.pump();
    expect((held(tester), shell.sent), ('uptime', ''));
    await press(tester, LogicalKeyboardKey.enter);
    expect(shell.sent, 'uptime\r');
  });

  testWidgets('the Ctrl keys of the phone act on the line as those of a keyboard', (tester) async {
    final shell = await open(
      tester,
      phone: true,
      options: TerminalOptions(inputLine: true, volumeUp: BarKey.parse('ctrl+d'), volumeDown: BarKey.parse('ctrl+c')),
    );
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, 'ls');
    await press(tester, LogicalKeyboardKey.audioVolumeUp);
    expect((held(tester), shell.sent), ('ls', ''), reason: 'it would close the shell');
    await press(tester, LogicalKeyboardKey.audioVolumeDown);
    expect(shell.sent, '\x03');
    expect(field.evaluate().isEmpty || held(tester).isEmpty, isTrue);
  });
}
