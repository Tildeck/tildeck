import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:xterm/xterm.dart';

import 'fake_shell.dart';

class AndroidKeyboard {
  AndroidKeyboard(this._tester);

  final WidgetTester _tester;

  bool resetsArriveLate = false;
  bool endsWithReplacement = false;
  int _resetsSeen = 0;

  int get resets => _calls('TextInput.setEditingState').length;

  int get _client => (_calls('TextInput.setClient').last.arguments as List).first as int;

  List<MethodCall> _calls(String method) => _tester.testTextInput.log.where((call) => call.method == method).toList();

  String text = '';
  TextRange _composing = TextRange.empty;
  TextSelection _selection = const TextSelection.collapsed(offset: 0);

  void takeResets() {
    final resets = _calls('TextInput.setEditingState');
    if (resets.length == _resetsSeen) return;
    _resetsSeen = resets.length;
    final state = TextEditingValue.fromJSON((resets.last.arguments as Map).cast<String, dynamic>());
    text = state.text;
    _composing = state.composing;
    _selection = state.selection;
  }

  Future<void> compose(String word) => _replaceWord(word, composing: true);

  Future<void> commit(String word) => _replaceWord(word, composing: false);

  Future<void> _replaceWord(String word, {required bool composing}) {
    final replaced = _composing.isValid ? _composing : TextRange.collapsed(text.length);
    return _edit(replaced, word, composing: composing);
  }

  Future<void> erase() => _edit(TextRange(start: text.length - 1, end: text.length), '', composing: false);

  Future<void> finishComposing() {
    _composing = TextRange.empty;
    return _send([]);
  }

  Future<void> composeAgain(int start) {
    _composing = TextRange(start: start, end: text.length);
    return _send([_delta(text, const TextRange(start: -1, end: -1), '')]);
  }

  Future<void> moveCursor(int offset) {
    _selection = TextSelection.collapsed(offset: offset);
    return _send([_delta(text, const TextRange(start: -1, end: -1), '')]);
  }

  Future<void> commitAndCompose(String committed, String composed) {
    final first = _replace(_composing, committed, composing: false);
    return _send([first, _replace(TextRange.collapsed(text.length), composed, composing: true)]);
  }

  Future<void> _edit(TextRange range, String replacement, {required bool composing}) {
    final replaced = _replace(range, replacement, composing: composing);
    return _send([replaced, if (!endsWithReplacement) _delta(text, const TextRange(start: -1, end: -1), '')]);
  }

  Map<String, Object> _replace(TextRange range, String replacement, {required bool composing}) {
    final oldText = text;
    text = text.replaceRange(range.start, range.end, replacement);
    final end = range.start + replacement.length;
    _selection = TextSelection.collapsed(offset: end);
    _composing = composing ? TextRange(start: range.start, end: end) : TextRange.empty;
    return _delta(oldText, range, replacement);
  }

  Map<String, Object> _delta(String oldText, TextRange range, String replacement) => {
    'oldText': oldText,
    'deltaText': replacement,
    'deltaStart': range.start,
    'deltaEnd': range.end,
    'selectionBase': _selection.baseOffset,
    'selectionExtent': _selection.extentOffset,
    'selectionAffinity': 'TextAffinity.downstream',
    'selectionIsDirectional': false,
    'composingBase': _composing.start,
    'composingExtent': _composing.end,
  };

  Future<void> _send(List<Map<String, Object>> deltas) async {
    await _tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithDeltas', [
          _client,
          {'deltas': deltas},
        ]),
      ),
      (_) {},
    );
    await _tester.pump();
    if (!resetsArriveLate) takeResets();
  }
}

void main() {
  Finder byKey(String key) => find.byKey(ValueKey(key));

  const erasable = '  ';

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(byKey(key));
    await tester.pump();
  }

  Future<void> typed(WidgetTester tester, String text, {required bool composing}) async {
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: composing ? TextRange(start: 0, end: text.length) : TextRange.empty,
      ),
    );
    await tester.pump();
  }

  Future<(FakeShell, AndroidKeyboard)> phone(
    WidgetTester tester, {
    TerminalOptions options = const TerminalOptions(),
  }) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell()..echoes = false;
    await showPanel(tester, shell, phone: true, options: options);
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.testTextInput.hasAnyClients, isTrue);
    return (shell, AndroidKeyboard(tester)..takeResets());
  }

  testWidgets('a held Ctrl takes a letter that the keyboard is still composing', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await tapKey(tester, 'key-ctrl');
    await keyboard.compose('x');
    expect(shell.sent, '\x18');
    expect(keyboard.text, erasable, reason: 'the next letter must not continue the word of a control key');
    await keyboard.compose('q');
    expect(shell.sent, '\x18q');
  });

  testWidgets('a word reaches the program letter by letter, and once', (tester) async {
    final (shell, keyboard) = await phone(tester);
    for (final typed in ['h', 'ht', 'hto', 'htop']) {
      await keyboard.compose(typed);
      expect(shell.sent, typed);
    }
    await keyboard.commit('htop ');
    expect(shell.sent, 'htop ');
    shell.forget();

    await keyboard.compose('ls');
    await keyboard.commit('ls');
    await keyboard.commit('\n');
    expect(shell.sent, 'ls\r');
    expect(keyboard.text, erasable, reason: 'a password must not stay in the field after Enter');
  });

  testWidgets('what the keyboard erases or corrects in a word is erased in the program', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('gti');
    await keyboard.compose('gt');
    expect(shell.sent, 'gti\x7f');
    shell.forget();
    await keyboard.commit('git ');
    expect(shell.sent, '\x7fit ');
    shell.forget();
    await keyboard.compose('a');
    await keyboard.commit('');
    expect(shell.sent, 'a\x7f');
  });

  testWidgets('erasing goes on past what the keyboard typed', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.commit('ls ');
    shell.forget();
    for (var i = 0; i < 6; i++) {
      await keyboard.erase();
      expect(keyboard.text, isNotEmpty);
    }
    expect(shell.sent, '\x7f' * 6);
  });

  testWidgets('moving the cursor in the keyboard sends nothing, and the next letter arrives whole', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.moveCursor(0);
    expect(tester.testTextInput.editingState!['selectionBase'], erasable.length);
    await keyboard.commit('x');
    expect(shell.sent, 'x');
  });

  testWidgets('a key of the bar ends the word', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('ab');
    await tapKey(tester, 'key-esc');
    keyboard.takeResets();
    expect(keyboard.text, erasable);
    await keyboard.compose('c');
    expect(shell.sent, 'ab\x1bc');
  });

  testWidgets('Hebrew on a composing keyboard is sent as typed, and Ctrl uses the key it is on', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\u05e9');
    await keyboard.compose('\u05e9\u05dc');
    expect(shell.sent, '\u05e9\u05dc');
    await keyboard.commit('\u05e9\u05dc');
    shell.forget();
    await tapKey(tester, 'key-ctrl');
    await keyboard.compose('\u05e1');
    expect(shell.sent, '\x18');
  });

  testWidgets('characters that are chosen wait for the choice, with the cursor after them', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\u304b\u3093');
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

    await keyboard.commit('\u6f22');
    expect(shell.sent, '\u6f22');
  });

  testWidgets('the keyboard is asked for plain keys, not for an e-mail address', (tester) async {
    await phone(tester);
    final type = tester.testTextInput.setClientArgs!['inputType'] as Map;
    expect(type['name'], 'TextInputType.text');
    expect(tester.testTextInput.setClientArgs!['enableSuggestions'], isFalse);
  });

  testWidgets('fast typing is sent once when the keyboard is reset late', (tester) async {
    final (shell, keyboard) = await phone(tester);
    keyboard.resetsArriveLate = true;
    final before = keyboard.resets;
    await keyboard.commit('l');
    await keyboard.commit('s');
    await keyboard.commit(' ');
    expect(shell.sent, 'ls ');
    expect(keyboard.resets, before, reason: 'a reset in the middle of an edit loses the letter');
    await keyboard.commit('\n');
    await keyboard.compose('c');
    await keyboard.compose('cd');
    keyboard.takeResets();
    expect(keyboard.text, erasable);
    await keyboard.compose('x');
    expect(shell.sent, 'ls \rcdx');
  });

  testWidgets('fast erasing erases once for each press when the keyboard is reset late', (tester) async {
    final (shell, keyboard) = await phone(tester);
    keyboard.resetsArriveLate = true;
    await keyboard.erase();
    await keyboard.erase();
    keyboard.takeResets();
    await keyboard.erase();
    expect(shell.sent, '\x7f\x7f\x7f');
  });

  testWidgets('a letter typed before the keyboard hears of a held Ctrl is a control key, and only it', (tester) async {
    final (shell, keyboard) = await phone(tester);
    keyboard.resetsArriveLate = true;
    await keyboard.compose('ls');
    await tapKey(tester, 'key-ctrl');
    await keyboard.compose('lsx');
    expect(shell.sent, 'ls\x18');
  });

  testWidgets('a locked Ctrl takes every letter of a composing keyboard', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await tapKey(tester, 'key-ctrl');
    await tapKey(tester, 'key-ctrl');
    await keyboard.compose('a');
    expect(keyboard.text, erasable);
    await keyboard.compose('b');
    expect(shell.sent, '\x01\x02');
  });

  testWidgets('waiting text is sent once when a key of the bar ends it', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    expect(shell.sent, isEmpty);
    await tapKey(tester, 'key-esc');
    expect(shell.sent, '\ud55c\x1b');
    keyboard.takeResets();
    await keyboard.commit('a');
    expect(shell.sent, '\ud55c\x1ba');
  });

  testWidgets('waiting text is not lost when a late reset cuts it off', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    keyboard.resetsArriveLate = true;
    await keyboard.commit('\ud55c\n');
    await keyboard.compose('\u3131');
    keyboard.takeResets();
    await keyboard.compose('\u314f');
    await keyboard.commit('\u314f');
    expect(shell.sent, '\ud55c\r\u3131\u314f');
  });

  testWidgets('waiting text is sent when the keyboard finishes it without changing it', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    await keyboard.finishComposing();
    expect(shell.sent, '\ud55c');
    await keyboard.commit(' ');
    expect(shell.sent, '\ud55c ');
  });

  testWidgets('waiting text goes before the Enter that ends it', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    keyboard.takeResets();
    expect(shell.sent, '\ud55c\r');
    expect(keyboard.text, erasable);
  });

  testWidgets('syllables keep their order when a held Ctrl ends the word between them', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    await tapKey(tester, 'key-ctrl');
    keyboard.takeResets();
    shell.forget();
    await keyboard.compose('\uae00');
    await keyboard.commitAndCompose('\uae00', '\u3131');
    expect(shell.sent, '\uae00\u3131');
  });

  testWidgets('a word arrives whole when the replaced text is the last change of an edit', (tester) async {
    final (shell, keyboard) = await phone(tester);
    keyboard.endsWithReplacement = true;
    await keyboard.compose('l');
    await keyboard.compose('ls');
    await keyboard.commitAndCompose('ls ', 'x');
    expect(shell.sent, 'ls x');
  });

  testWidgets('a syllable that was sent is not erased when the keyboard composes it again', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    await keyboard.commit('\ud55c ');
    await keyboard.erase();
    shell.forget();
    await keyboard.composeAgain(erasable.length);
    await keyboard.finishComposing();
    expect(shell.sent, isEmpty);
    await keyboard.composeAgain(erasable.length);
    await keyboard.compose('\ud558');
    await keyboard.commit('\ud558');
    expect(shell.sent, '\x7f\ud558');
  });

  testWidgets('text that the app puts on the line ends the word of the keyboard', (tester) async {
    final (shell, keyboard) = await phone(tester);
    for (final change in [
      () => shell.session.complete('git status'),
      () => shell.session.paste('git status'),
      () => shell.session.run('git status'),
    ]) {
      await keyboard.commit('git');
      change();
      keyboard.takeResets();
      expect(keyboard.text, erasable);
    }
  });

  testWidgets('waiting text of a lost connection is dropped', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.compose('\ud55c');
    shell.hangUp();
    await tester.pump();
    shell.session.reconnection.stop();
    keyboard.takeResets();
    expect(keyboard.text, erasable);
    expect(shell.sent, isEmpty);
  });

  testWidgets('the field does not grow without end', (tester) async {
    final (shell, keyboard) = await phone(tester);
    for (var i = 0; i < 70; i++) {
      await keyboard.commit('word ');
    }
    expect(shell.sent, 'word ' * 70);
    expect(keyboard.text.length, lessThan(256));
  });

  testWidgets('waiting text is sent once when the keyboard closes', (tester) async {
    final (shell, keyboard) = await phone(tester);
    final view = tester.state<TerminalViewState>(find.byType(TerminalView));
    await keyboard.compose('\ud55c');
    view.closeKeyboard();
    await tester.pump();
    expect(shell.sent, '\ud55c');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await tapKey(tester, 'key-esc');
    expect(shell.sent, '\ud55c\x1b');

    view.requestKeyboard();
    await tester.pump();
    keyboard.takeResets();
    await keyboard.compose('\uae00');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(shell.sent, '\ud55c\x1b\uae00');
  });

  testWidgets('Enter arrives in each way a keyboard sends it', (tester) async {
    final (shell, keyboard) = await phone(tester);
    await keyboard.commit('\n');
    await keyboard.commit('\r\n');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    expect(shell.sent, '\r\r\r');
  });

  testWidgets('waiting text that wraps on the last row stays visible with its cursor', (tester) async {
    final (shell, keyboard) = await phone(tester);
    final terminal = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
    shell.print('\n' * 200);
    await tester.pumpAndSettle();
    await keyboard.compose('\u304b' * 80);

    final cursors = <Rect>[];
    expect(
      terminal,
      paints..everything((method, arguments) {
        if (method == #drawRect) cursors.add(arguments.first as Rect);
        return true;
      }),
    );
    expect(cursors.last.bottom, lessThanOrEqualTo(terminal.size.height));
    expect(cursors.last.top, greaterThan(terminal.size.height - 3 * terminal.cellSize.height));
  });

  testWidgets('a held Ctrl takes a composing letter in the input line too', (tester) async {
    final (shell, _) = await phone(tester, options: const TerminalOptions(inputLine: true));
    await tester.pump(const Duration(seconds: 1));
    await tapKey(tester, 'inputLineField');
    await tapKey(tester, 'key-ctrl');
    await typed(tester, 'x', composing: true);
    expect(shell.sent, '\x18');
  });

  testWidgets('on a computer a word waits until it is composed', (tester) async {
    final shell = FakeShell()..echoes = false;
    await showPanel(tester, shell);
    await typed(tester, 'ni', composing: true);
    expect(shell.sent, isEmpty);
    await typed(tester, '\u4f60', composing: false);
    expect(shell.sent, '\u4f60');
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
}
