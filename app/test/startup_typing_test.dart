import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/autocomplete.dart';
import 'package:tildeck/ssh/command_line.dart';
import 'package:tildeck/ssh/startup_typing.dart';
import 'package:xterm/xterm.dart';

import 'test_secrets.dart';

void main() {
  late Terminal terminal;
  late CommandLine line;
  late StartupTyping startup;
  late int runs;

  setUp(() {
    terminal = Terminal()..resize(80, 24);
    line = CommandLine(terminal, LineTracker());
    runs = 0;
    startup = StartupTyping(line, () => runs++);
  });

  void print(String text) {
    terminal.write(text);
    startup.outputArrived();
  }

  void type(String text) {
    line.feed(text);
    startup.typed();
  }

  Future<int> after(WidgetTester tester, Duration time) async {
    await tester.pump(time);
    return runs;
  }

  const moment = Duration(milliseconds: 200);
  const long = Duration(minutes: 5);

  testWidgets('waits for the shell that follows the sign-in, also after a wrong password', (tester) async {
    print('Welcome to web\r\nweb login: ');
    expect(await after(tester, long), 0);
    type('ops\r');
    print('ops\r\nPassword: ');
    expect(await after(tester, long), 0);
    type('${testSecret()}\r');
    print('\r\nLogin incorrect\r\nweb login: ');
    expect(await after(tester, long), 0);
    type('ops\r');
    print('ops\r\nPassword: ');
    type('${testSecret()}\r');
    print('\r\nLast login: today\r\n');
    expect(await after(tester, long), 0);
    print(r'ops@web:~$ ');
    expect(await after(tester, moment), 1);
    print('\r\nops@web:~\$ ');
    expect(await after(tester, long), 1, reason: 'only once');
  });

  testWidgets('gives the sign-in time to appear before it takes a prompt without one', (tester) async {
    print('<<< web >>>');
    expect(await after(tester, moment), 0);
    print('\r\nlogin: ');
    expect(await after(tester, long), 0);
    print('\r\nweb# ');
    expect(await after(tester, const Duration(seconds: 2)), 1);
  });

  testWidgets('is never typed into a question or a banner that ends like a prompt', (tester) async {
    for (final question in ['<<< web >>>', 'web>', 'Login>', 'web Username> ', 'Password>']) {
      print('\r\n$question');
      expect(await after(tester, long), 0, reason: question);
    }
    type('${testSecret()}\r');
    print('\r\nLogin> ');
    expect(await after(tester, long), 0, reason: 'the password was wrong');
    for (final question in [
      'OTP>',
      'Verification code> ',
      'Enter your one-time code (6 digits)>',
      'PIN>',
      'Enter OTP for user@example.com>',
    ]) {
      print('\r\n$question');
      expect(await after(tester, long), 0, reason: question);
    }
    print('\r\nweb> ');
    expect(await after(tester, moment), 1);
  });

  testWidgets('leaves the shell to the user who was faster, and ends with the connection', (tester) async {
    print(r'web$ ');
    type('l');
    print('l');
    type('s\r');
    print('s\r\nfile\r\nweb\$ ');
    expect(await after(tester, long), 0);

    startup = StartupTyping(line, () => runs++);
    print('\r\nweb\$ ');
    startup.cancel();
    expect(await after(tester, long), 0);
  });
}
