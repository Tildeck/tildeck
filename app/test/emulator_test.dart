import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/session_marks.dart';
import 'package:tildeck/terminal/terminal_text.dart';
import 'package:xterm/xterm.dart';

String shown(Terminal terminal, int fromLine, int toLine) =>
    terminal.buffer.getText(BufferRangeLine(CellOffset(0, fromLine), CellOffset(terminal.viewWidth, toLine)));

(Terminal, List<String>) recorded() {
  final sent = <String>[];
  return (Terminal(onOutput: sent.add), sent);
}

Future<void> pumpView(WidgetTester tester, Terminal terminal, {TerminalController? controller}) => tester.pumpWidget(
  MaterialApp(
    home: TerminalView(terminal, controller: controller, autofocus: true, padding: const EdgeInsets.all(8)),
  ),
);

RenderTerminal render(WidgetTester tester) => tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;

Offset cellAt(WidgetTester tester, int x, int y) {
  final box = render(tester);
  return box.localToGlobal(box.getOffset(CellOffset(x, y)) + box.cellSize.center(Offset.zero));
}

void main() {
  group('copying', () {
    test('tabs and skipped columns become spaces', () {
      final terminal = Terminal()..write('\tcc -o app\r\nname\tsize\r\na\x1b[5Cb');
      expect(shown(terminal, 0, 2), '        cc -o app\nname    size\na     b');
    });

    test('a line that wraps is one line, also after the rest of it was erased', () {
      final terminal = Terminal()..resize(10, 5);
      terminal.write('0123456789ab\x1b[Kcd\r\nnext');
      expect(shown(terminal, 0, 2), '0123456789abcd\nnext');
    });

    test('wide characters leave no gaps', () {
      final terminal = Terminal()..resize(5, 5);
      terminal.write('ab\u6f22\u5b57c');
      expect(shown(terminal, 0, 1), 'ab\u6f22\u5b57c');
    });
  });

  group('characters without a column of their own', () {
    test('leave the cursor where the shell has it, and are copied', () {
      for (final (name, text, column) in [
        ('a decomposed accent', 'cafe\u0301', 4),
        ('vowel points', '\u05e9\u05b8\u05dc\u05d5\u05b9\u05dd', 4),
        ('a mark after a wide character', '\u6f22\u0301b', 3),
        ('direction marks', 'a\u2066bc\u2069', 3),
        ('a joined emoji', '\u{1F468}\u200d\u{1F469}', 4),
        ('two marks', 'a\u0301\u0327b', 2),
      ]) {
        final terminal = Terminal()..write(text);
        expect(terminal.buffer.cursorX, column, reason: name);
        expect(shown(terminal, 0, 0), text, reason: name);
      }
      expect((Terminal()..write('\u200fab')).buffer.cursorX, 2);
    });

    test('stay with their character at the edge and when the terminal is resized', () {
      final terminal = Terminal()..resize(4, 5);
      terminal.write('cafe\u0301s');
      expect(terminal.buffer.cursorX, 1);
      terminal.resize(10, 5);
      expect(shown(terminal, 0, 0), 'cafe\u0301s');
    });

    test('are found where they are shown', () {
      final terminal = Terminal()..write('cafe\u0301 bar');
      final line = LogicalLine.at(terminal, 0);
      final at = line.text.indexOf('bar');
      expect(line.span(at, at + 3), const CellSpan(CellOffset(5, 0), CellOffset(8, 0)));
    });
  });

  group('lines keep their place', () {
    test('after the scrollback is cleared', () {
      final terminal = Terminal()..write([for (var i = 0; i < 60; i++) 'line $i'].join('\r\n'));
      terminal.write('\x1b[H\x1b[2J\x1b[3Jfresh');
      expect(terminal.buffer.createAnchor(0, 0).offset, const CellOffset(0, 0));
      terminal.resize(60, 24);
      expect(shown(terminal, 0, 0), 'fresh');
    });

    test('after a full scrollback and a resize', () {
      final terminal = Terminal(maxLines: 40)..write([for (var i = 0; i < 100; i++) 'line $i'].join('\r\n'));
      terminal.resize(50, 24);
      expect(shown(terminal, terminal.buffer.height - 1, terminal.buffer.height - 1), 'line 99');
    });

    test('after a full-screen program scrolls, so its text can be selected', () {
      final terminal = Terminal()..write('\x1b[?1049h');
      terminal.write([for (var i = 0; i < 40; i++) 'row $i'].join('\r\n'));
      final controller = TerminalController();
      controller.setSelection(terminal.buffer.createAnchor(0, 5), terminal.buffer.createAnchor(80, 6));
      expect(terminal.buffer.getText(controller.selection), 'row 21\nrow 22');
    });
  });

  group('the mouse in programs', () {
    const down = TerminalMouseButtonState.down;

    test('the old mode reports the row that was clicked', () {
      final (terminal, sent) = recorded();
      terminal.write('\x1b[?1000h');
      terminal.mouseInput(TerminalMouseButton.left, down, const CellOffset(4, 9));
      expect(sent, [
        '\x1b[M${String.fromCharCodes([32, 32 + 5, 32 + 10])}',
      ]);
    });

    test('drags are reported in mode 1002, and every move in 1003', () {
      final (terminal, sent) = recorded();
      void drag() => terminal.mouseInput(TerminalMouseButton.left, down, const CellOffset(1, 1), motion: true);
      void move() => terminal.mouseInput(TerminalMouseButton.none, down, const CellOffset(2, 2), motion: true);
      terminal.write('\x1b[?1006h\x1b[?1000h');
      drag();
      move();
      expect(sent, isEmpty);
      terminal.write('\x1b[?1002h');
      drag();
      move();
      expect(sent, ['\x1b[<32;2;2M']);
      sent.clear();
      terminal.write('\x1b[?1003h');
      drag();
      move();
      expect(sent, ['\x1b[<32;2;2M', '\x1b[<35;3;3M']);
    });

    testWidgets('press, drag, and release reach the program; with Shift they select', (tester) async {
      final (terminal, sent) = recorded();
      final controller = TerminalController();
      terminal.write('\x1b[?1049h\x1b[?1002h\x1b[?1006hsome words here');
      await pumpView(tester, terminal, controller: controller);
      sent.clear();

      final mouse = await tester.startGesture(cellAt(tester, 2, 0), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 200));
      await mouse.moveTo(cellAt(tester, 12, 3));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(sent, ['\x1b[<0;3;1M', '\x1b[<32;13;4M', '\x1b[<0;13;4m']);
      expect(controller.selection, isNull);

      sent.clear();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      final selecting = await tester.startGesture(cellAt(tester, 5, 0), kind: PointerDeviceKind.mouse);
      await selecting.moveTo(cellAt(tester, 7, 0));
      await selecting.moveTo(cellAt(tester, 9, 0));
      await selecting.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(const Duration(milliseconds: 400));
      expect(sent, isEmpty);
      expect(terminal.buffer.getText(controller.selection), 'words');
    });

    testWidgets('one turn of the wheel is one event, where the pointer is', (tester) async {
      final (terminal, sent) = recorded();
      terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
      await pumpView(tester, terminal);
      sent.clear();
      final wheel = TestPointer(1, PointerDeviceKind.mouse)..hover(cellAt(tester, 10, 5));
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 100)));
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, -100)));
      expect(sent, ['\x1b[<65;11;6M', '\x1b[<64;11;6M']);
    });
  });

  group('keys', () {
    testWidgets('Ctrl+A and Ctrl+V reach the program', (tester) async {
      final (terminal, sent) = recorded();
      await pumpView(tester, terminal);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(sent, ['\x01', '\x16']);
    });

    testWidgets(
      'on Android, AltGr types its character and right Alt with a plain key is Meta',
      (tester) async {
        final (terminal, sent) = recorded();
        await pumpView(tester, terminal);
        Future<bool> press(LogicalKeyboardKey alt, LogicalKeyboardKey key, String? character) async {
          await tester.sendKeyDownEvent(alt);
          final handled = await tester.sendKeyDownEvent(key, character: character);
          await tester.sendKeyUpEvent(key);
          await tester.sendKeyUpEvent(alt);
          return handled;
        }

        for (final (key, character) in [
          (LogicalKeyboardKey.keyQ, '@'),
          (LogicalKeyboardKey.digit7, '{'),
          (LogicalKeyboardKey.keyE, '\u20ac'),
        ]) {
          expect(await press(LogicalKeyboardKey.altRight, key, character), isFalse, reason: 'the text input types it');
        }
        expect(sent, isEmpty);
        await press(LogicalKeyboardKey.altRight, LogicalKeyboardKey.keyQ, null);
        await press(LogicalKeyboardKey.altRight, LogicalKeyboardKey.keyQ, 'q');
        await press(LogicalKeyboardKey.altLeft, LogicalKeyboardKey.keyQ, '@');
        expect(sent, ['\x1bq', '\x1bq', '\x1bq']);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    test('arrows follow the cursor key mode, and carry their modifiers', () {
      final (terminal, sent) = recorded();
      terminal.keyInput(TerminalKey.arrowUp);
      terminal.write('\x1b[?1h');
      terminal.keyInput(TerminalKey.arrowUp);
      terminal.keyInput(TerminalKey.arrowUp, alt: true);
      terminal.keyInput(TerminalKey.arrowLeft, shift: true);
      expect(sent, ['\x1b[A', '\x1bOA', '\x1b[1;3A', '\x1b[1;2D']);
    });

    test('Alt sends Escape and the character', () {
      final (terminal, sent) = recorded();
      terminal
        ..keyInput(TerminalKey.keyB, alt: true)
        ..keyInput(TerminalKey.keyB, alt: true, shift: true)
        ..keyInput(TerminalKey.period, alt: true)
        ..keyInput(TerminalKey.digit3, alt: true)
        ..keyInput(TerminalKey.backspace, alt: true);
      expect(sent, ['\x1bb', '\x1bB', '\x1b.', '\x1b3', '\x1b\x7f']);
    });
  });

  group('pasting', () {
    test('every line ending is one Enter', () {
      final (terminal, sent) = recorded();
      terminal.paste('a\r\nb\nc\rd');
      expect(sent, ['a\rb\rc\rd']);
    });

    test('the text cannot end the paste itself', () {
      final (terminal, sent) = recorded();
      terminal.write('\x1b[?2004h');
      terminal.paste('ls\x1b[20\x1b[201~1~\nrm');
      expect(sent, ['\x1b[200~ls\rrm\x1b[201~']);
    });
  });

  group('sequences', () {
    test('a program links its text to an address, through colour changes', () {
      final terminal = Terminal()
        ..write('see \x1b]8;id=1;https://example.com/a;b\x1b\\the \x1b[31mdocs\x1b[0m!\x1b]8;;\x07 end');
      expect(terminal.linkAt(const CellOffset(3, 0)), isNull);
      expect(terminal.linkAt(const CellOffset(4, 0)), 'https://example.com/a;b');
      expect(terminal.linkAt(const CellOffset(12, 0)), 'https://example.com/a;b');
      expect(terminal.linkAt(const CellOffset(13, 0)), isNull);
    });

    test('a link left open by a dropped connection does not reach what comes after it', () {
      final terminal = Terminal()..write('\x1b]8;;https://example.com\x07ab${terminalModesReset}cd');
      expect(terminal.linkAt(const CellOffset(1, 0)), 'https://example.com');
      expect(terminal.linkAt(const CellOffset(2, 0)), isNull);
    });

    test('the title keeps its semicolons', () {
      final titles = <String>[];
      Terminal(onTitleChange: titles.add).write('\x1b]0;vim; a.txt\x07');
      expect(titles, ['vim; a.txt']);
    });

    test('questions this terminal does not answer are not printed', () {
      final terminal = Terminal()..write('\x1bP+q544e\x1b\\ok');
      expect(shown(terminal, 0, 0), 'ok');
    });

    test('a string that never ends does not hold the output back for ever', () {
      final terminal = Terminal()..write('\x1b]52;c;');
      for (var i = 0; i < 20; i++) {
        terminal.write('x' * 64 * 1024);
      }
      terminal.write('\r\nback');
      expect(terminal.buffer.getText(), endsWith('back'));
    });
  });

  test('clearing keeps the prompt, and a full-screen program its screen', () {
    final terminal = Terminal()..write('${[for (var i = 0; i < 50; i++) 'line $i'].join('\r\n')}\r\n\$ typed');
    terminal.clearAll();
    expect(terminal.buffer.getText().trimRight(), r'$ typed');
    expect((terminal.buffer.height, terminal.buffer.cursorY), (24, 0));
    terminal.write('\r\nmore');
    expect(shown(terminal, 0, 1), '\$ typed\nmore');
    terminal.write('\x1b[?1049h\x1b[Heditor');
    terminal.clearAll();
    expect(shown(terminal, 0, 0), 'editor');
  });
}
