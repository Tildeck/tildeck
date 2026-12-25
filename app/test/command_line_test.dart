import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/autocomplete.dart';
import 'package:tildeck/ssh/command_line.dart';
import 'package:xterm/xterm.dart';

void main() {
  late Terminal terminal;
  late CommandLine line;

  setUp(() {
    terminal = Terminal()..resize(20, 6);
    line = CommandLine(terminal, LineTracker());
    terminal.write('web:/srv\$ ');
    line.feed('sleep 9999\r');
  });

  test('the cursor passing the prompt while the shell redraws a full line is not a free prompt', () {
    terminal.write('sleep 9999 \r\x1b[A');
    for (var column = 0; column < 19; column++) {
      terminal.write('\x1b[C');
      expect(line.isAtPrompt, isFalse, reason: 'column ${column + 1}');
    }
  });

  test('the next prompt is free, also in another folder and with a clock at the right edge', () {
    terminal.write('sleep 9999\r\n');
    expect(line.isAtPrompt, isFalse);
    terminal.write('web:/srv\$ ');
    expect(line.isAtPrompt, isTrue);
    terminal.write('\r\x1b[Kweb:/\$ ');
    expect(line.isAtPrompt, isTrue);
    terminal.write('\x1b7\x1b[16G12:30\x1b8');
    expect(line.isAtPrompt, isTrue);
  });
}
