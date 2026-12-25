import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:xterm/xterm.dart';

import 'fake_shell.dart';

void main() {
  Finder byKey(String key) => find.byKey(ValueKey(key));

  const erasable = '  ';

  Future<void> compose(WidgetTester tester, String word, {String before = erasable}) async {
    final text = '$before$word';
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: TextRange(start: before.length, end: text.length),
      ),
    );
    await tester.pump();
  }

  Future<void> commit(WidgetTester tester, String word, {String before = erasable}) async {
    final text = '$before$word';
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    await tester.pump();
  }

  String keyboardText(WidgetTester tester) => tester.testTextInput.editingState!['text'] as String;

  Future<FakeShell> phone(WidgetTester tester, {TerminalOptions options = const TerminalOptions()}) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell()..echoes = false;
    await showPanel(tester, shell, phone: true, options: options);
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.testTextInput.hasAnyClients, isTrue);
    return shell;
  }

  testWidgets('a held Ctrl takes a letter that the keyboard is still composing', (tester) async {
    final shell = await phone(tester);
    await tester.tap(byKey('key-ctrl'));
    await tester.pump();
    await compose(tester, 'x');
    expect(shell.sent, '\x18');
    expect(keyboardText(tester), erasable, reason: 'the next letter must not continue the word of a control key');
    await compose(tester, 'q');
    expect(shell.sent, '\x18q');
  });

  testWidgets('a word reaches the program letter by letter, and once', (tester) async {
    final shell = await phone(tester);
    for (final typed in ['h', 'ht', 'hto', 'htop']) {
      await compose(tester, typed);
      expect(shell.sent, typed);
    }
    await commit(tester, 'htop ');
    expect(shell.sent, 'htop ');
    expect(keyboardText(tester), erasable);
    shell.forget();

    await compose(tester, 'ls');
    await commit(tester, 'ls');
    await commit(tester, '\n');
    expect(shell.sent, 'ls\r');
  });

  testWidgets('what the keyboard erases or corrects in a word is erased in the program', (tester) async {
    final shell = await phone(tester);
    await compose(tester, 'gti');
    await compose(tester, 'gt');
    expect(shell.sent, 'gti\x7f');
    shell.forget();
    await commit(tester, 'git ');
    expect(shell.sent, '\x7fit ');
    shell.forget();
    await compose(tester, 'a');
    await commit(tester, '');
    expect(shell.sent, 'a\x7f');
  });

  testWidgets('erasing goes on past what the keyboard typed', (tester) async {
    final shell = await phone(tester);
    await commit(tester, 'ls ');
    shell.forget();
    for (var i = 0; i < 3; i++) {
      await commit(tester, '', before: ' ');
      expect(keyboardText(tester), erasable);
    }
    expect(shell.sent, '\x7f\x7f\x7f');
  });

  testWidgets('moving the cursor in the keyboard sends nothing, and the next letter arrives whole', (tester) async {
    final shell = await phone(tester);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: erasable, selection: TextSelection.collapsed(offset: 0)),
    );
    await tester.pump();
    expect(tester.testTextInput.editingState!['selectionBase'], erasable.length);
    await commit(tester, 'x');
    expect(shell.sent, 'x');
  });

  testWidgets('a key of the bar ends the word', (tester) async {
    final shell = await phone(tester);
    await compose(tester, 'ab');
    await tester.tap(byKey('key-esc'));
    await tester.pump();
    expect(keyboardText(tester), erasable);
    await compose(tester, 'c');
    expect(shell.sent, 'ab\x1bc');
  });

  testWidgets('Hebrew on a composing keyboard is sent as typed, and Ctrl uses the key it is on', (tester) async {
    final shell = await phone(tester);
    await compose(tester, '\u05e9');
    await compose(tester, '\u05e9\u05dc');
    expect(shell.sent, '\u05e9\u05dc');
    await commit(tester, '\u05e9\u05dc');
    shell.forget();
    await tester.tap(byKey('key-ctrl'));
    await tester.pump();
    await compose(tester, '\u05e1');
    expect(shell.sent, '\x18');
  });

  testWidgets('characters that are chosen wait for the choice, with the cursor after them', (tester) async {
    final shell = await phone(tester);
    await compose(tester, '\u304b\u3093');
    expect(shell.sent, isEmpty);

    final terminal = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
    final cursors = <Rect>[];
    expect(
      terminal,
      paints..everything((method, arguments) {
        if (method == #drawRect) cursors.add(arguments.first as Rect);
        return true;
      }),
    );
    final start = terminal.cursorOffset.dx;
    expect(cursors.last.left, greaterThan(start + terminal.cellSize.width));

    await commit(tester, '\u6f22');
    expect(shell.sent, '\u6f22');
  });

  testWidgets('the keyboard is asked for plain keys, not for an e-mail address', (tester) async {
    await phone(tester);
    final type = tester.testTextInput.setClientArgs!['inputType'] as Map;
    expect(type['name'], 'TextInputType.text');
    expect(tester.testTextInput.setClientArgs!['enableSuggestions'], isFalse);
  });

  testWidgets('a held Ctrl takes a composing letter in the input line too', (tester) async {
    final shell = await phone(tester, options: const TerminalOptions(inputLine: true));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(byKey('inputLineField'));
    await tester.pump();
    await tester.tap(byKey('key-ctrl'));
    await tester.pump();
    await compose(tester, 'x', before: '');
    expect(shell.sent, '\x18');
  });

  testWidgets('on a computer a word waits until it is composed', (tester) async {
    final shell = FakeShell()..echoes = false;
    await showPanel(tester, shell);
    await compose(tester, 'ni', before: '');
    expect(shell.sent, isEmpty);
    await commit(tester, '\u4f60', before: '');
    expect(shell.sent, '\u4f60');
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
