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

class _RepeatsCounted extends Terminal {
  int repeats = 0;

  @override
  void repeatPreviousCharacter(int count) => repeats += count;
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

  group('a double click selects', () {
    String? word(Terminal terminal, int x, [int y = 0]) {
      final range = terminal.buffer.getWordBoundary(CellOffset(x, y));
      return range == null ? null : terminal.buffer.getText(range);
    }

    test('a whole address, path, or name', () {
      for (final (text, whole) in [
        ('from 192.168.1.5 port 22', '192.168.1.5'),
        ('tail /var/log/nginx/access.log now', '/var/log/nginx/access.log'),
        ('up: my-app_web-1 (healthy)', 'my-app_web-1'),
        ('ping host.example.com.', 'host.example.com'),
        ('error in /etc/nginx/nginx.conf: no such file', '/etc/nginx/nginx.conf'),
        (r'dir C:\Users\me ok', r'C:\Users\me'),
        ('name="web 01"', 'name='),
        ("echo 'one-two',three", 'one-two'),
        ('\u2502left\u2502right\u2502', 'left'),
        ('see \u6f22\u5b57 here', '\u6f22\u5b57'),
      ]) {
        final terminal = Terminal()..write(text);
        expect(word(terminal, text.indexOf(whole) + 1), whole, reason: text);
      }
    });

    test('nothing between words, and dots on their own', () {
      final terminal = Terminal()..write('a   ..');
      expect(word(terminal, 2), isNull);
      expect(word(terminal, 4), isNotNull);
    });

    test('a path that goes on in the next row', () {
      final terminal = Terminal()..resize(12, 5);
      terminal.write('see /var/log/nginx/access.log\r\nnext');
      expect(word(terminal, 6), '/var/log/nginx/access.log');
      expect(word(terminal, 3, 1), '/var/log/nginx/access.log');
      expect(word(terminal, 1, 3), 'next');
    });
  });

  group('with automatic wrapping off', () {
    test('long lines are cut at the edge', () {
      final terminal = Terminal()..resize(10, 5);
      terminal.write('\x1b[?7l0123456789abc\r\nnext\x1b[?7h');
      expect(shown(terminal, 0, 1), '012345678c\nnext');
      expect(terminal.buffer.cursorY, 1);
    });

    test('a wide character stays whole', () {
      final terminal = Terminal()..resize(5, 5);
      terminal.write('\x1b[?7labcde\u6f22');
      expect(shown(terminal, 0, 0), 'abc\u6f22');
    });
  });

  group('when the width changes, the cursor stays with its line', () {
    int row(Terminal terminal, String text) => [
      for (var y = 0; y < terminal.buffer.height; y++) shown(terminal, y, y),
    ].indexWhere((line) => line.startsWith(text));

    Terminal welcomed(int width, int height) => Terminal()
      ..resize(width, height)
      ..write('${'welcome ' * 10}\r\nLast login\r\n\$ ');

    test('after lines above it are joined', () {
      final terminal = welcomed(20, 24)..resize(80, 24);
      expect(terminal.buffer.absoluteCursorY, row(terminal, r'$'));
      terminal.write('\r\$ ls');
      expect(terminal.buffer.getText().trimRight(), endsWith('Last login\n\$ ls'));
    });

    test('after lines above it are split, without scrolling text out of an empty screen', () {
      final terminal = welcomed(80, 24)..resize(20, 24);
      expect(terminal.buffer.absoluteCursorY, row(terminal, r'$'));
      expect(terminal.buffer.scrollBack, 0);
    });

    test('with lines above the screen', () {
      final terminal = welcomed(20, 24);
      terminal
        ..write([for (var i = 0; i < 60; i++) '\r\nline $i'].join())
        ..write('\r\n# ')
        ..resize(80, 30);
      expect(terminal.buffer.absoluteCursorY, row(terminal, '#'));
      expect(terminal.buffer.cursorY, 29);
      terminal.resize(15, 10);
      expect(terminal.buffer.absoluteCursorY, row(terminal, '#'));
    });

    test('and the shell can draw a long command again in its place', () {
      for (final (from, to) in [(20, 80), (80, 20), (20, 30), (30, 20)]) {
        final command = '\$ tar -czf backup.tar.gz /var/www /etc/nginx';
        final terminal = Terminal()
          ..resize(from, 24)
          ..write('before\r\n$command');
        final up = (command.length - 1) ~/ from;
        terminal.resize(to, 24);
        terminal.write('\r${up > 0 ? '\x1b[${up}A' : ''}\x1b[J$command');
        expect(terminal.buffer.getText().trimRight(), 'before\n$command', reason: '$from to $to');
      }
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
      terminal
        ..write('\r\n')
        ..resize(10, 5);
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

  group('styles', () {
    int attributes(Terminal terminal, int x) => terminal.buffer.lines[0].getAttributes(x);
    int foreground(Terminal terminal, int x) => terminal.buffer.lines[0].getForeground(x);
    int background(Terminal terminal, int x) => terminal.buffer.lines[0].getBackground(x);
    int rgb(int color) => color | CellColor.rgb;
    int palette(int index) => index | CellColor.palette;

    test('normal weight ends both bold and faint', () {
      final terminal = Terminal()..write('\x1b[1;2ma\x1b[22mb');
      expect((attributes(terminal, 0), attributes(terminal, 1)), (CellAttr.bold | CellAttr.faint, 0));
    });

    test('keyboard modes and other private sequences are not styles', () {
      for (final sequence in ['>4;2m', '>4;m', '?4m', '1;4 m', '>1u', '?1r', '?5S']) {
        final terminal = Terminal()..write('\r\nx\x1b[H\x1b[${sequence}a');
        expect(attributes(terminal, 0), 0, reason: sequence);
        expect(shown(terminal, 0, 1), 'a\nx', reason: sequence);
      }
    });

    test('colons group the numbers of one style', () {
      for (final (sequence, expectedForeground, expectedBackground, expectedAttributes) in [
        ('4:3', 0, 0, CellAttr.underline),
        ('4;4:0', 0, 0, 0),
        ('38:2::10:20:30', rgb(0x0a141e), 0, 0),
        ('38:2:10:20:30', rgb(0x0a141e), 0, 0),
        ('48:2:1:10:20:30;1', 0, rgb(0x0a141e), CellAttr.bold),
        ('38:5:208;48:5:17', palette(208), palette(17), 0),
        ('4:3;58:2::1:2:3;3', 0, 0, CellAttr.underline | CellAttr.italic),
        ('58:5:1', 0, 0, 0),
      ]) {
        final terminal = Terminal()..write('\x1b[${sequence}mx');
        expect(
          (foreground(terminal, 0), background(terminal, 0), attributes(terminal, 0)),
          (expectedForeground, expectedBackground, expectedAttributes),
          reason: sequence,
        );
      }
    });

    test('colours written with semicolons take their numbers, and a cut one changes nothing', () {
      for (final (sequence, expectedForeground, expectedAttributes) in [
        ('38;2;10;20;30;1', rgb(0x0a141e), CellAttr.bold),
        ('38;5;208;4', palette(208), CellAttr.underline),
        ('58;5;1;3', 0, CellAttr.italic),
        ('58;2;1;4;7;3', 0, CellAttr.italic),
        ('38', 0, 0),
        ('38;5', 0, 0),
        ('38;2;1;4', 0, 0),
        ('38;5;900', 0, 0),
      ]) {
        final terminal = Terminal()..write('\x1b[${sequence}mx');
        expect(
          (foreground(terminal, 0), attributes(terminal, 0)),
          (expectedForeground, expectedAttributes),
          reason: sequence,
        );
      }
    });

    test('an empty first number is a reset', () {
      final terminal = Terminal()..write('\x1b[4m\x1b[;1mx');
      expect(attributes(terminal, 0), CellAttr.bold);
    });
  });

  group('the cursor', () {
    (int, int) place(Terminal terminal) => (terminal.buffer.cursorX, terminal.buffer.cursorY);

    test('goes to a row or a column given alone', () {
      for (final (sequence, expected) in [
        ('5H', (0, 4)),
        (';5H', (4, 0)),
        ('5;H', (0, 4)),
        ('H', (0, 0)),
        ('0;0H', (0, 0)),
        ('3;7f', (6, 2)),
      ]) {
        final terminal = Terminal()..write('\x1b[10;10H\x1b[$sequence');
        expect(place(terminal), expected, reason: sequence);
      }
    });

    test('scrolls in the whole screen when the margins have no end', () {
      final terminal = Terminal()..write('\x1b[5;r');
      expect((terminal.buffer.marginTop, terminal.buffer.marginBottom), (4, 23));
    });

    test('is saved and restored, also after the screen got smaller', () {
      final terminal = Terminal()..write('\x1b[20;30H\x1b[s\x1b[H\x1b[u');
      expect(place(terminal), (29, 19));
      terminal
        ..write('\x1b[H')
        ..resize(20, 10)
        ..write('\x1b[ux');
      expect(place(terminal), (1, 9));
    });

    test('takes the shape the program asks for, until it gives it back', () {
      final terminal = Terminal();
      for (final (style, shape, blinks) in [
        ('6', TerminalCursorType.verticalBar, false),
        ('5', TerminalCursorType.verticalBar, true),
        ('4', TerminalCursorType.underline, false),
        ('3', TerminalCursorType.underline, true),
        ('2', TerminalCursorType.block, false),
        ('1', TerminalCursorType.block, true),
        ('0', null, false),
        ('5', TerminalCursorType.verticalBar, true),
        ('', null, false),
      ]) {
        terminal.write('\x1b[$style q');
        expect((terminal.cursorShapeOfProgram, terminal.cursorBlinks), (shape, blinks), reason: '"$style"');
      }
      terminal.write('\x1b[?12h');
      expect(terminal.cursorBlinks, isTrue);
      terminal.write('\x1b[?12l\x1b[6 q$terminalModesReset');
      expect((terminal.cursorShapeOfProgram, terminal.cursorBlinks), (null, false));
    });

    testWidgets('is drawn in the shape of the program, then in the one the user chose', (tester) async {
      final terminal = Terminal();
      Future<void> pump() => tester.pumpWidget(
        MaterialApp(home: TerminalView(terminal, autofocus: true, cursorType: TerminalCursorType.underline)),
      );
      await pump();
      await tester.pump();
      final underline = paints..line();
      expect(render(tester), underline);
      terminal.write('\x1b[2 q');
      await tester.pump();
      expect(render(tester), isNot(underline));
      terminal.write('\x1b[0 q');
      await tester.pump();
      expect(render(tester), underline);
    });

    testWidgets('blinks while the terminal has the keyboard, and shows again with new output', (tester) async {
      final terminal = Terminal()..write('\x1b[5 q');
      await pumpView(tester, terminal);
      await tester.pump();
      final cursor = paints..line();
      expect(render(tester), cursor);
      await tester.pump(const Duration(milliseconds: 700));
      expect(render(tester), isNot(cursor));
      terminal.write('x');
      await tester.pump();
      expect(render(tester), cursor);
      await tester.pump(const Duration(milliseconds: 700));
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      expect(render(tester), paints..rect(style: PaintingStyle.stroke));
      await tester.pump(const Duration(milliseconds: 700));
      expect(render(tester), paints..rect(style: PaintingStyle.stroke));
    });
  });

  testWidgets('a program that asks is told when the terminal gets and loses the keyboard', (tester) async {
    final (terminal, sent) = recorded();
    await pumpView(tester, terminal);
    await tester.pump();
    final focus = FocusManager.instance.primaryFocus!;
    focus.unfocus();
    await tester.pump();
    expect(sent, isEmpty);
    terminal.write('\x1b[?1004h');
    focus.requestFocus();
    await tester.pump();
    focus.unfocus();
    await tester.pump();
    expect(sent, ['\x1b[I', '\x1b[O']);
  });

  test('a full reset gives back a clean terminal', () {
    final (terminal, sent) = recorded();
    terminal
      ..write([for (var i = 0; i < 60; i++) 'line $i'].join('\r\n'))
      ..write('\x1b]8;;https://example.com\x07\x1b[3g\x1b[1;31m\x1b[5;10r\x1b[?1;6;1000;1004;1006;2004h\x1b[4h\x1b[5 q')
      ..write('\x1b[?7;25l\x1b(0\x1b[?1049h\x1b)0\x0e\x1b[7;7Hqqq')
      ..write('\x1bc\tq');
    expect(shown(terminal, 0, 0), '        q');
    expect((terminal.isUsingAltBuffer, terminal.buffer.height, terminal.buffer.cursorY), (false, 24, 0));
    expect((terminal.buffer.marginTop, terminal.buffer.marginBottom), (0, 23));
    expect(terminal.buffer.lines[0].getAttributes(8), 0);
    expect(terminal.buffer.lines[0].getForeground(8), 0);
    expect(terminal.linkAt(const CellOffset(8, 0)), isNull);
    expect((terminal.cursorVisibleMode, terminal.autoWrapMode, terminal.insertMode), (true, true, false));
    expect((terminal.mouseMode, terminal.mouseReportMode), (MouseMode.none, MouseReportMode.normal));
    expect((terminal.cursorShapeOfProgram, terminal.cursorBlinks), (null, false));
    terminal
      ..keyInput(TerminalKey.arrowUp)
      ..focusInput(true)
      ..paste('a')
      ..write('\x1b[?1049h');
    expect(sent, ['\x1b[A', 'a']);
    expect(shown(terminal, 0, 23).trim(), isEmpty);
  });

  test('the text before the cursor ends with the last character, also a wide one', () {
    final terminal = Terminal()..write('cat \u6f22\u5b57');
    CellOffset cursor() => CellOffset(terminal.buffer.cursorX, terminal.buffer.absoluteCursorY);
    expect(LogicalLine.at(terminal, 0).splitAt(cursor()).before, 'cat \u6f22\u5b57');
    terminal.write('\x1b[2C');
    expect(LogicalLine.at(terminal, 0).splitAt(cursor()).before, 'cat \u6f22\u5b57  ');
  });

  group('hostile and cut sequences', () {
    test('numbers beyond any screen are held to a limit', () {
      final terminal = Terminal()..write('\x1b[38;5;18446744073709551000mx');
      expect(terminal.buffer.lines[0].getForeground(0), 0);
      for (final wrapsToNegative in ['18446744073709551000', '9223372036854775808']) {
        for (final command in 'ABCDEFGHIJKLMPSTX@bdfr'.split('')) {
          Terminal()
            ..write('text\r\nmore')
            ..write('\x1b[$wrapsToNegative$command')
            ..write('ok');
        }
      }
    });

    test('a character is not repeated without end', () {
      final terminal = _RepeatsCounted()..write('x\x1b[400000000b');
      expect(terminal.repeats, 65535);
    });

    test('a sequence that was cut gives way to the next one', () {
      final terminal = Terminal()..write('\x1b[3\x1b[1mok');
      expect(shown(terminal, 0, 0), 'ok');
      expect(terminal.buffer.lines[0].getAttributes(0), CellAttr.bold);
    });

    test('a sequence without an end does not hold up what follows', () {
      const longestSequence = 512 * 1024, piece = 32 * 1024;
      final terminal = Terminal()..write('\x1b[');
      for (var written = 0; written <= longestSequence; written += piece) {
        expect(terminal.buffer.cursorX, 0);
        terminal.write('1' * piece);
      }
      expect(terminal.buffer.cursorX, greaterThan(0), reason: 'the sequence is given up, not read again');
      terminal.write('\r\nok');
      expect(shown(terminal, terminal.buffer.absoluteCursorY, terminal.buffer.absoluteCursorY), 'ok');
    });

    test('a program cannot give the terminal another size than its window', () {
      final (terminal, _) = recorded();
      final sizes = <(int, int)>[];
      terminal
        ..onResize = ((width, height, _, _) => sizes.add((width, height)))
        ..write('\x1b[8;200;300t');
      expect((terminal.viewWidth, terminal.viewHeight, sizes.length), (80, 24, 0));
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
