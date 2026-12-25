import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/activity.dart';
import 'package:tildeck/ssh/command_options.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

import 'fake_shell.dart';
import 'test_secrets.dart';

/// A Telnet server that keeps what it is sent.
class Device {
  late final ServerSocket server;
  final received = BytesBuilder();
  Socket? client;

  Future<void> start() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((s) {
      client = s;
      s.listen(received.add);
    });
  }

  String get text => latin1.decode(received.toBytes());
}

Future<bool> _trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

Future<void> _until(bool Function() condition, [String what = '']) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue, reason: what);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await CommandOptions.load();
  });

  test('typing reaches the other session; replies to the program and app input do not', () async {
    final a = Device();
    final b = Device();
    await a.start();
    await b.start();
    final connector = SshConnector(knownHosts: MemoryKnownHosts());
    final savedPassword = testSecret();
    TerminalSession open(Device d) => TerminalSession(
      ConnectionTarget(
        host: '127.0.0.1',
        port: d.server.port,
        username: '',
        password: savedPassword,
        protocol: ConnectionProtocol.telnet,
      ),
    );
    final one = open(a);
    final two = open(b);
    addTearDown(() {
      one.disconnect();
      two.disconnect();
      a.server.close();
      b.server.close();
    });
    unawaited(one.start(connector, _trust));
    unawaited(two.start(connector, _trust));
    await _until(() => one.state == SessionState.connected && two.state == SessionState.connected, 'connected');
    one.alsoTypedIn = [two];

    one.terminal.textInput('uptime\r');
    await _until(() => b.text.contains('uptime\r'), 'broadcast');

    // The program asks the terminal where its cursor is: the answer is for
    // that program only.
    var activity = 0;
    void active() => activity++;
    userActivity.addListener(active);
    addTearDown(() => userActivity.removeListener(active));
    a.client!.add(utf8.encode('\x1b[6n'));
    await _until(() => RegExp(r'\x1b\[\d+;\d+R').hasMatch(a.text), 'cursor report');
    expect(activity, 0, reason: 'nobody typed, so the vault may lock');
    one.terminal.write('Password: ');
    one.atPasswordPrompt = true;
    one.fillPassword();
    one.run('ls');
    await _until(() => a.text.contains('ls\r'), 'snippet');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // Booleans, the password first: a failure never prints the traffic,
    // which may hold the password.
    expect(b.text.contains(savedPassword), isFalse, reason: 'no saved password');
    expect(a.text.contains(savedPassword), isTrue, reason: 'the saved password went to its own session');
    expect(b.text.contains('\x1b['), isFalse, reason: 'no cursor report');
    expect(b.text.contains('ls'), isFalse, reason: 'no snippet');

    one.alsoTypedIn = const [];
    one.terminal.textInput('w');
    await _until(() => a.text.endsWith('w'));
    expect(activity, greaterThan(0));
    expect(b.text.endsWith('w'), isFalse, reason: 'off again');
  });

  Future<(FakeShell, FakeShell)> typedTogether(WidgetTester tester) async {
    final here = FakeShell(), other = FakeShell(prompt: r'ops@db:~$ ');
    await showPanel(tester, here);
    await other.open(tester);
    here.session.alsoTypedIn = [other.session];
    return (here, other);
  }

  Future<void> type(WidgetTester tester, FakeShell shell, String text) async {
    for (final character in text.split('')) {
      shell.session.terminal.textInput(character);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('a key reaches each session in the form that its own program asked for', (tester) async {
    final (here, other) = await typedTogether(tester);
    here.print('\x1b[>3u\x1b[?1h');
    await tester.pump();
    here.forget();
    other.forget();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect((here.sent, other.sent), ('\x1b[99;5u\x1b[99;5:3u', '\x03'));
  });

  testWidgets('the release of a key reaches the session whose program asked for it', (tester) async {
    final (here, other) = await typedTogether(tester);
    other.print('\x1b[>3u');
    await tester.pump();
    here.forget();
    other.forget();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect((here.sent, other.sent), ('\x1b[A', '\x1b[A\x1b[1;1:3A'));
  });

  testWidgets('an accepted suggestion runs the same command in every session', (tester) async {
    final (here, other) = await typedTogether(tester);
    here.session.history = ['rm -rf /srv/app/cache'];
    await type(tester, here, 'rm -rf /srv/app');
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));
    expect(here.commands, ['rm -rf /srv/app/cache']);
    expect(other.commands, here.commands);
  });

  group('a line that holds a password the app typed', () {
    final password = testSecret();

    testWidgets('gets no suggestions, so none of it reaches the other session', (tester) async {
      final (here, other) = await typedTogether(tester);
      await type(tester, here, 'curl -u ops:');
      here.session.typePassword(password);
      await tester.pump();
      await type(tester, here, ' --hea');
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 100));
      expect(other.sent.contains(password), isFalse);

      await press(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      await type(tester, here, 'curl --hea');
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 100));
      expect(other.line, 'curl --head', reason: 'the next line is an ordinary one');
    });

    testWidgets('gets none after the password was typed over in part either', (tester) async {
      final (here, _) = await typedTogether(tester);
      await type(tester, here, 'curl -u ops:');
      here.session.typePassword(password);
      await tester.pump();
      await type(tester, here, '\x7f --hea');
      expect(here.session.lineToComplete() == null, isTrue);
    });

    testWidgets('gets none and is not kept when it is recalled', (tester) async {
      final (here, _) = await typedTogether(tester);
      final command = 'curl -u ops:$password';
      await type(tester, here, 'curl -u ops:');
      here.session.typePassword(password);
      await tester.pump();
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      here.echoes = false;
      await press(tester, LogicalKeyboardKey.arrowUp);
      here.showLine(command);
      await tester.pump(const Duration(milliseconds: 100));
      expect(here.session.terminal.buffer.getText().split(command), hasLength(3), reason: 'typed and recalled');
      final offered = here.session.lineToComplete();
      here.echoes = true;
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      expect(here.commands.last == command, isTrue);
      expect(here.session.commands.isEmpty, isTrue);
      expect(offered == null, isTrue);
    });
  });

  testWidgets('a command chosen from the history replaces the line each session has', (tester) async {
    final (here, other) = await typedTogether(tester);
    await type(tester, other, 'sudo ');
    await type(tester, here, 'ls');
    expect((here.line, other.line), ('ls', 'sudo ls'));
    here.session.complete('uptime');
    await tester.pump();
    expect((here.line, other.line), ('uptime', 'uptime'));
    here.session.eraseTyped();
    await tester.pump();
    expect((here.line, other.line), ('', ''));
  });

  testWidgets('pasted text is wrapped the way each session asks for', (tester) async {
    final (here, other) = await typedTogether(tester);
    here.echoes = other.echoes = false;
    here.print('\x1b[?2004h');
    await tester.pump();
    here.session.paste('uptime');
    expect((here.sent, other.sent), ('\x1b[200~uptime\x1b[201~', 'uptime'));

    other.print('\x1b[?2004h');
    here
      ..forget()
      ..print('\x1b[?2004l');
    other.forget();
    await tester.pump();
    here.session.terminal.paste('one\ntwo');
    expect((here.sent, other.sent), ('one\rtwo', '\x1b[200~one\rtwo\x1b[201~'));
  });

  testWidgets('several pasted lines ask first when any session would run them', (tester) async {
    final (here, other) = await typedTogether(tester);
    here.echoes = other.echoes = false;
    FakeClipboard(tester).text = 'one\ntwo';
    here.print('\x1b[?2004h');
    await tester.pump();
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    await tester.pumpAndSettle();
    expect((here.sent, other.sent), ('', ''));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    other.print('\x1b[?2004h');
    await tester.pump();
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    await tester.pumpAndSettle();
    expect(other.sent, '\x1b[200~one\rtwo\x1b[201~');
  });
}
