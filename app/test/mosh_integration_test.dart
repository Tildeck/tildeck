import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart' show Size;
import 'package:flutter/services.dart' show MethodCall, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/mosh/session.dart';
import 'package:tildeck/mosh/start.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ssh/watched_socket.dart';
import 'package:tildeck/terminal/session_log.dart';
import 'package:tildeck/terminal/session_marks.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart';

import 'session_lifecycle_integration_test.dart' show RecordingConnector, recordBackground;
import 'shell_harness.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_MOSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];

Future<bool> trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

ConnectionTarget target({String? command, ConnectionTarget? jump, String? startup}) => ConnectionTarget(
  host: host!,
  port: port,
  username: user,
  password: password,
  mosh: true,
  moshCommand: command,
  jump: jump,
  startupCommand: startup,
);

class Relay {
  Relay._(this._front, this._server, this._serverPort) {
    _front.listen((event) {
      final datagram = event == RawSocketEvent.read ? _front.receive() : null;
      if (datagram == null) return;
      if (_client?.port != datagram.port) clients++;
      _client = datagram;
      if (deafServer) return;
      _pass(() => _back?.send(datagram.data, _server, _serverPort));
    });
  }

  static Future<Relay> open(InternetAddress server, int serverPort) async {
    final relay = Relay._(await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0), server, serverPort);
    await relay.move();
    addTearDown(relay.close);
    return relay;
  }

  final RawDatagramSocket _front;
  final InternetAddress _server;
  final int _serverPort;
  RawDatagramSocket? _back;
  Datagram? _client;
  final _random = Random(7);

  int clients = 0;
  bool down = false;
  bool deafServer = false;
  Datagram? heard;
  double loss = 0;
  Duration delay = Duration.zero;
  Duration jitter = Duration.zero;

  int get port => _front.port;

  Future<void> move() async {
    final old = _back;
    final back = _back = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    back.listen((event) {
      final datagram = event == RawSocketEvent.read ? back.receive() : null;
      if (datagram != null) _pass(() => _toClient(heard = datagram));
    });
    old?.close();
  }

  void _toClient(Datagram datagram) => _front.send(datagram.data, _client!.address, _client!.port);

  void replay() => _toClient(heard!);

  void _pass(void Function() send) {
    if (down || _random.nextDouble() < loss) return;
    final wait = delay + jitter * _random.nextDouble();
    wait == Duration.zero ? send() : Timer(wait, send);
  }

  void close() {
    _front.close();
    _back?.close();
  }
}

void main() {
  final skip = host == null && env['TILDECK_REQUIRE_SSH_TESTS'] == null
      ? 'no test Mosh server in the environment'
      : null;

  group('Mosh', skip: skip, () {
    setUpAll(() {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test Mosh server was provided.');
    });

    Future<void> until(bool Function() done, String what, Terminal terminal, {int seconds = 15}) async {
      final wait = Stopwatch()..start();
      while (!done()) {
        if (wait.elapsed.inSeconds >= seconds) {
          fail('timed out waiting for $what; the screen:\n${terminal.buffer.getText().trimRight()}');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    group('from the app', () {
      TerminalSession session(ConnectionTarget to) {
        final session = TerminalSession(to);
        addTearDown(session.dispose);
        session.terminal.resize(100, 30);
        return session;
      }

      Future<TerminalSession> open(ConnectionTarget to) async {
        final opened = session(to);
        unawaited(opened.start(SshConnector(knownHosts: MemoryKnownHosts()), trust));
        await until(() => opened.state != SessionState.connecting, 'the connection', opened.terminal);
        expect(opened.problem, isNull);
        return opened;
      }

      String screen(TerminalSession s) => s.terminal.buffer.getText();

      Future<ConnectProblem?> failure(ConnectionTarget to) async {
        final failed = session(to);
        await failed.start(SshConnector(knownHosts: MemoryKnownHosts()), trust);
        expect(failed.state, SessionState.closed);
        return failed.problem;
      }

      test('a shell with the window size it is told, a startup command, Unicode, and its exit', () async {
        final s = await open(target(startup: r'echo "started-$((40 + 2))"'));
        await until(() => screen(s).contains('started-42'), 'the startup command', s.terminal);
        s.run(r'echo "size:$(stty size)"');
        await until(() => screen(s).contains('size:30 100'), 'the window size', s.terminal);
        s.terminal.resize(90, 20);
        s.run(r'echo "now:$(stty size)"');
        await until(() => screen(s).contains('now:20 90'), 'the new size', s.terminal);
        s.run(r"printf 'caf\303\251 \327\251\327\234\327\225\327\235 \346\274\242\345\255\227 %s\n' end");
        final text = String.fromCharCodes([
          ...'caf\u00e9 '.codeUnits,
          0x5e9,
          0x5dc,
          0x5d5,
          0x5dd,
          0x20,
          0x6f22,
          0x5b57,
          ...' end'.codeUnits,
        ]);
        await until(() => screen(s).contains(text), 'the Unicode text', s.terminal);
        s.run('exit');
        await until(() => s.state == SessionState.closed, 'the end', s.terminal);
        expect(s.problem, isNull);
      });

      test('the cursor keys reach a program in the form it asked for', () async {
        final s = await open(target());
        s.run(
          r"printf '\033[?1l'; stty -echo; echo ready; head -c 3 | od -An -c; printf '\033[?1h'; echo again; read -r; head -c 3 | od -An -c",
        );
        await until(() => screen(s).contains('\nready'), 'the first reader', s.terminal);
        s.terminal
          ..keyInput(TerminalKey.arrowUp)
          ..textInput('\r');
        await until(() => screen(s).contains('033   [   A'), 'the normal form', s.terminal);
        await until(() => screen(s).contains('again'), 'the second reader', s.terminal);
        s.terminal
          ..keyInput(TerminalKey.arrowUp)
          ..textInput('\r');
        await until(() => screen(s).contains('033   O   A'), 'the application form', s.terminal);
      });

      test('the session log has the output, line by line', () async {
        final dir = await Directory.systemTemp.createTemp('tildeck-mosh');
        addTearDown(() => dir.delete(recursive: true));
        final s = session(target());
        final log = s.log = await SessionLog.open(dir, 'web', DateTime.now());
        unawaited(s.start(SshConnector(knownHosts: MemoryKnownHosts()), trust));
        await until(() => s.state == SessionState.connected, 'the connection', s.terminal);
        s.run('seq 501 505; exit');
        await until(() => s.state == SessionState.closed, 'the end', s.terminal);
        await log.close();
        await until(() => log.file.readAsStringSync().contains('501\n502\n503\n504\n505\n'), 'the log', s.terminal);
      });

      test('its SSH connection closes once Mosh runs, and is never lent to files', () async {
        final connector = RecordingConnector(knownHosts: MemoryKnownHosts());
        final s = session(target());
        unawaited(s.start(connector, trust));
        await until(() => s.state == SessionState.connected, 'the connection', s.terminal);
        expect(s.client, isNull);
        await until(() => connector.clients.single.isClosed, 'the end of the SSH connection', s.terminal);
        s.run(r'echo "alone-$((40 + 2))"');
        await until(() => screen(s).contains('alone-42'), 'an answer without SSH', s.terminal);
      });

      Future<void> type(TerminalSession s, String text) async {
        for (final key in text.split('')) {
          s.terminal.textInput(key);
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }

      test('commands are kept as typed or recalled, and hidden or full screen typing is not', () async {
        final s = await open(target());
        await until(() => screen(s).trimRight().endsWith(r'$'), 'the first prompt', s.terminal);
        await type(s, r'echo "one-$((40 + 2))"');
        s.terminal.textInput('\r');
        await until(() => screen(s).contains('one-42'), 'the first command', s.terminal);
        s.run('uname -a');
        await until(() => screen(s).contains('Linux '), 'the second command', s.terminal);
        s.terminal
          ..keyInput(TerminalKey.arrowUp)
          ..keyInput(TerminalKey.arrowUp);
        await until(() => 'echo "one-'.allMatches(screen(s)).length == 2, 'the recalled command', s.terminal);
        s.terminal.textInput('\r');
        await until(() => 'one-42'.allMatches(screen(s)).length == 2, 'its output', s.terminal);
        expect(s.commands, ['uname -a', r'echo "one-$((40 + 2))"']);

        await type(s, r'stty -echo; printf "Password: "; read -r p; stty echo; echo "[$p]"');
        s.terminal.textInput('\r');
        await until(() => s.atPasswordPrompt, 'the password prompt', s.terminal);
        await type(s, 'hidden words');
        s.terminal.textInput('\r');
        await until(() => screen(s).contains('[hidden words]'), 'the end of the prompt', s.terminal);
        expect(s.atPasswordPrompt, isFalse);

        await type(s, 'vi /tmp/mosh-notes');
        s.terminal.textInput('\r');
        await until(() => screen(s).contains('\n~'), 'the editor', s.terminal);
        await type(s, 'iuname of it\r');
        await type(s, 'uname');
        expect(s.commandLine.text, isNull);
        s.terminal.textInput('\x1b');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await type(s, ':q!');
        s.terminal.textInput('\r');
        await until(() => screen(s).trimRight().endsWith(r'$'), 'the prompt', s.terminal);
        s.run(r'echo "left-$((40 + 2))"');
        await until(() => screen(s).contains('left-42'), 'the shell', s.terminal);
        expect(s.commands.any((command) => command.contains('hidden') || command.contains('of it')), isFalse);
        expect(s.commands.last, r'echo "left-$((40 + 2))"');
        expect(s.commands, contains('vi /tmp/mosh-notes'));
      });

      test('the title, copied text and clearing work as over SSH', () async {
        final s = await open(target());
        final copied = <String>[];
        s.terminal.onPrivateOSC = (code, arguments) => copied.add([code, ...arguments].join(';'));
        s.run(r"printf '\033]0;build 7\007\033]52;c;aGk=\007'; read -r");
        await until(() => s.programTitle.value == 'build 7', 'the title', s.terminal);
        await until(() => copied.contains('52;c;aGk='), 'the copied text', s.terminal);
        s.terminal.textInput('\r');
        s.run(r'echo "shown-$((40 + 2))"');
        await until(() => screen(s).contains('shown-42'), 'some output', s.terminal);
        await type(s, 'half a line');
        s.clear();
        await until(() => !screen(s).contains('shown-42'), 'an empty screen', s.terminal);
        await until(() => screen(s).contains('half a line'), 'the line being typed', s.terminal);
      });

      test('the last screen stays after the end, and a reconnection is marked below it', () async {
        final s = await open(target());
        s
          ..autoReconnect = true
          ..markText = ((mark) => switch (mark) {
            SessionMark.dropped => 'LOST',
            SessionMark.reconnected => 'BACK',
          });
        s.run(r'echo "first-$((40 + 2))"');
        await until(() => screen(s).contains('first-42'), 'the first screen', s.terminal);
        s.run('exit');
        await until(() => s.state == SessionState.closed, 'the end', s.terminal);
        expect((s.problem, s.reconnecting, s.terminal.isUsingAltBuffer), (null, false, false));
        expect(screen(s), contains('first-42'));

        await Future.any([s.reconnect(), Future<void>.delayed(const Duration(seconds: 5))]);
        await until(() => s.state == SessionState.connected, 'the new connection', s.terminal);
        s.run(r'echo "second-$((40 + 2))"');
        await until(() => screen(s).contains('second-42'), 'the second screen', s.terminal);
        s.disconnect();
        final all = screen(s);
        final order = [
          for (final text in ['first-42', 'BACK', 'second-42']) all.indexOf(text),
        ];
        expect(order, everyElement(greaterThanOrEqualTo(0)));
        expect(order, [...order]..sort());
        expect((s.state, s.problem, all.contains('LOST')), (SessionState.closed, null, false));
      });

      test('the connection log tells how Mosh started, or why it did not', () async {
        Iterable<LogStep> steps(TerminalSession s) => s.connectionLog.entries.map((entry) => entry.step);
        final s = await open(target());
        expect(steps(s), containsAllInOrder([LogStep.signedIn, LogStep.moshStarting, LogStep.moshWaiting]));
        expect(steps(s).last, LogStep.shellOpen);
        final failed = session(target(command: 'no-such-mosh-server new'));
        await failed.start(SshConnector(knownHosts: MemoryKnownHosts()), trust);
        expect(failed.connectionLog.entries.last.problem, ConnectProblem.moshMissing);
        expect((failed.failedToConnect, failed.reconnecting), (true, false));
      });

      test('disconnected while it waits for UDP, it stays closed and leaves the terminal as it was', () async {
        const key = 'AAAAAAAAAAAAAAAAAAAAAA';
        final s = session(target(command: 'echo "MOSH CONNECT 60999 $key"'))..terminal.write('kept');
        unawaited(s.start(SshConnector(knownHosts: MemoryKnownHosts()), trust));
        await until(() => s.connectionLog.has(LogStep.moshWaiting), 'the wait', s.terminal);
        s.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect((s.state, s.problem, s.terminal.isUsingAltBuffer), (SessionState.closed, null, false));
        expect(screen(s), startsWith('kept'));
      });

      test('ending it ends mosh-server on the server', () async {
        final s = await open(target());
        s.run(r'echo "parent:$PPID:"');
        final line = RegExp(r'parent:(\d+):');
        await until(() => line.hasMatch(screen(s)), 'the process number', s.terminal);
        final process = line.firstMatch(screen(s))!.group(1);
        final client = await SshConnector(knownHosts: MemoryKnownHosts()).connect(target(), promptHostKey: trust);
        addTearDown(client.close);
        Future<bool> runs() async =>
            String.fromCharCodes(await client.run('kill -0 $process 2>/dev/null && echo runs')).contains('runs');
        expect(await runs(), isTrue);
        await s.endMosh();
        expect(s.state, SessionState.closed);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(await runs(), isFalse);
      });

      test('suggestions still come from the history of the server', () async {
        final first = await open(target());
        first.run(r'echo "uptime --mosh-mark" >> ~/.bash_history; echo "kept-$((40 + 2))"');
        await until(() => screen(first).contains('kept-42'), 'the history file', first.terminal);
        final s = await open(target());
        await until(() => s.history.contains('uptime --mosh-mark'), 'the history', s.terminal);
      });

      test('a jump host or a proxy is refused before anything is sent', () async {
        final jump = ConnectionTarget(host: host!, port: port, username: user, password: password);
        expect(await failure(target(jump: jump)), ConnectProblem.moshIndirect);
      });

      test('a missing mosh-server and a command that fails are told apart', () async {
        expect(await failure(target(command: 'no-such-mosh-server new')), ConnectProblem.moshMissing);
        expect(await failure(target(command: 'mosh-server new -p nonsense')), ConnectProblem.moshFailed);
      });

      test('a UDP port that does not answer is told apart', () async {
        const key = 'AAAAAAAAAAAAAAAAAAAAAA';
        expect(await failure(target(command: 'echo "MOSH CONNECT 60999 $key"')), ConnectProblem.moshBlocked);
      });

      test('a server without the usual locale is asked with another', () async {
        final client = await SshConnector(knownHosts: MemoryKnownHosts()).connect(target(), promptHostKey: trust);
        addTearDown(client.close);
        final server = await startMoshServer(client, command: 'LANG=C mosh-server new -s -c 256 -p 61100:61110');
        expect(server.port, inInclusiveRange(61100, 61110));
        expect(server.key, hasLength(16));
      });
    });

    group('in the app window', () {
      HostEntry server({String? command}) => HostEntry(
        id: 'server',
        name: 'Server',
        host: host!,
        port: port,
        username: user,
        password: password,
        mosh: true,
        moshCommand: command,
      );

      Future<(Shell, RecordingConnector)> start(WidgetTester tester, HostEntry entry, {Size? size}) async {
        final connector = RecordingConnector(knownHosts: MemoryKnownHosts());
        final shell = await Shell.start(
          tester,
          size: size ?? const Size(1280, 800),
          connector: connector,
          hosts: [entry],
        );
        await shell.tap('host-server');
        await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
        await tester.tap(shell.key('trustHostKey'));
        return (shell, connector);
      }

      TerminalSession sessionIn(WidgetTester tester) =>
          tester.widget<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false)).session;

      Future<void> end(WidgetTester tester, Shell shell, TerminalSession session) async {
        var ended = false;
        unawaited(session.endMosh().whenComplete(() => ended = true));
        await shell.until(() => ended, 'the end of Mosh');
      }

      testWidgets('files opened from a Mosh tab sign in by themselves', (tester) async {
        final (shell, connector) = await start(tester, server(), size: const Size(360, 740));
        await shell.until(() => shell.shows('openFiles'), 'the terminal');
        final session = sessionIn(tester);
        expect(find.textContaining('Mosh    UTF-8'), findsOneWidget);
        await shell.until(() => connector.clients.single.isClosed, 'the end of its SSH connection');
        await shell.tap('openFiles');
        await shell.until(() => find.text('/config').evaluate().isNotEmpty, 'the files');
        expect(connector.clients, hasLength(2));
        await end(tester, shell, session);
        expect(connector.clients.last.isClosed, isFalse, reason: 'the files do not end with the terminal');
      });

      testWidgets('Android counts it among the open connections, and Disconnect all ends it', (tester) async {
        final calls = recordBackground(tester);
        final (shell, connector) = await start(tester, server(), size: const Size(360, 740));
        await shell.until(() => shell.shows('openFiles'), 'the terminal');
        final session = sessionIn(tester);
        await shell.until(() => connector.clients.single.isClosed, 'the end of its SSH connection');
        await shell.settle();
        final shown = calls.lastWhere((call) => call.arguments is Map).arguments as Map;
        expect(shown['title'], '1 connection is open');
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'tildeck/background',
          const StandardMethodCodec().encodeMethodCall(const MethodCall('disconnectAll')),
          (_) {},
        );
        await shell.until(() => calls.last.method == 'hide', 'the notification to go');
        expect((session.state, session.problem), (SessionState.closed, null));
        await shell.settle(120);
      });

      testWidgets('plain SSH, once chosen, stays the way of the tab', (tester) async {
        final (shell, _) = await start(tester, server(command: 'no-such-mosh-server new'));
        await shell.until(() => shell.shows('plainSsh'), 'the offer of plain SSH');
        expect(shell.shows('editFailedHost'), isTrue);
        final session = sessionIn(tester);
        await shell.tap('plainSsh');
        await shell.until(() => session.state == SessionState.connected, 'plain SSH');
        expect(session.client, isNotNull);
        expect(find.textContaining('SSH    UTF-8'), findsOneWidget);
        session.disconnect();
        await shell.settle();
        await shell.tap('reconnectNow');
        await shell.until(() => session.state == SessionState.connected, 'plain SSH again');
        expect(session.target.mosh, isFalse);
        session.disconnect();
        await shell.settle();
      });

      testWidgets('leaving the app ends Mosh on the server first', (tester) async {
        final (shell, _) = await start(tester, server());
        await shell.until(() => shell.shows('openFiles'), 'the terminal');
        await shell.settle();
        final session = sessionIn(tester);
        AppExitResponse? answer;
        unawaited(tester.binding.handleRequestAppExit().then((response) => answer = response));
        await shell.settle();
        expect(answer, isNull, reason: 'an open Mosh session is asked about');
        await shell.tap('confirmClose');
        await shell.until(() => answer != null, 'the answer');
        expect((answer, session.state), (AppExitResponse.exit, SessionState.closed));
        await shell.settle(120);
      });
    });

    group('over a bad network', () {
      late Terminal terminal;
      late MoshSession session;
      late Relay relay;
      var silences = 0;

      Future<void> open({double loss = 0, Duration delay = Duration.zero, Duration jitter = Duration.zero}) async {
        silences = 0;
        final client = await SshConnector(knownHosts: MemoryKnownHosts()).connect(target(), promptHostKey: trust);
        final server = await startMoshServer(client);
        final address = (client.socket as WatchedSocket).address!;
        client.close();
        relay = await Relay.open(address, server.port);
        relay
          ..loss = loss
          ..delay = delay
          ..jitter = jitter;
        terminal = Terminal()..resize(100, 30);
        session = MoshSession(
          terminal,
          InternetAddress.loopbackIPv4,
          MoshServer(relay.port, server.key),
          onOutput: (_) {},
          onSilence: () => silences++,
        );
        addTearDown(session.close);
        session.show();
        terminal
          ..onOutput = ((data) => session.write(Uint8List.fromList(data.codeUnits)))
          ..onResize = (w, h, _, _) => session.resize(w, h);
        await session.ready.timeout(const Duration(seconds: 20));
      }

      String screen() => terminal.buffer.getText();
      Future<void> see(String text, {int seconds = 15}) =>
          until(() => screen().contains(text), text, terminal, seconds: seconds);

      Future<void> type(String text) async {
        for (final key in text.split('')) {
          terminal.textInput(key);
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
      }

      test('a third of the datagrams lost and the rest out of order', () async {
        await open(loss: 0.3, delay: const Duration(milliseconds: 20), jitter: const Duration(milliseconds: 80));
        await type('echo "typed-\$((40 + 2))"\r');
        await see('typed-42', seconds: 40);
        for (var round = 0; round < 6; round++) {
          await type('clear; seq ${round * 100} ${round * 100 + 20}; echo "round-\$(($round + 100))"\r');
          await see('round-${round + 100}', seconds: 40);
        }
        relay
          ..loss = 0
          ..jitter = Duration.zero;
        await type('clear; seq 7000 7020; echo "last-\$((40 + 2))"\r');
        await see('last-42');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final lines = screen().split('\n').map((l) => l.trimRight()).toList();
        final first = lines.indexOf('7000');
        expect(first, greaterThanOrEqualTo(0));
        expect(lines.sublist(first, first + 22), [for (var i = 7000; i <= 7020; i++) '$i', 'last-42']);
      });

      test('a screen larger than one datagram', () async {
        await open();
        await type("clear; head -c 200000 /dev/urandom | base64 -w 99 | head -28; echo big-\$((40 + 2))\r");
        await see('big-42');
        final lines = screen().split('\n').map((l) => l.trimRight()).toList();
        final end = lines.lastIndexWhere((l) => l.contains('big-42'));
        final random = RegExp(r'^[A-Za-z0-9+/]{99}$');
        for (final line in lines.sublist(end - 27, end)) {
          expect(line, matches(random));
        }
      });

      test('text longer than one datagram is taken whole', () async {
        await open(loss: 0.1, delay: const Duration(milliseconds: 10));
        await type('stty -echo; cat > /tmp/mosh-paste; stty echo; md5sum < /tmp/mosh-paste\r');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final line = '${'0123456789abcdef' * 8}\r';
        terminal.textInput(line * 600);
        terminal.textInput('\x04');
        final expected = await Process.run('sh', [
          '-c',
          "i=0; while [ \$i -lt 600 ]; do printf '%s\\n' '${line.trim()}'; i=\$((i+1)); done | md5sum",
        ]);
        await see((expected.stdout as String).split(' ').first, seconds: 40);
      });

      test('twenty seconds without a network, then a new address', () async {
        await open();
        await type('echo "before-\$((40 + 2))"\r');
        await see('before-42');
        expect(session.silence, isNull);
        final clients = relay.clients;
        relay.down = true;
        await type('echo "meanwhile-\$((40 + 2))"\r');
        await Future<void>.delayed(const Duration(seconds: 20));
        expect(session.silence!.inSeconds, inInclusiveRange(18, 24));
        expect(silences, greaterThan(8));
        await relay.move();
        relay.down = false;
        await see('meanwhile-42', seconds: 8);
        expect(session.silence, isNull);
        expect(relay.clients, greaterThan(clients));
        await type('echo "after-\$((40 + 2))"\r');
        await see('after-42');
      }, timeout: const Timeout(Duration(seconds: 90)));

      group('a window that shrinks and returns to its size', () {
        Future<void> fillScreen() async {
          await open();
          await type('clear; seq 7000 7040; echo "full-\$((40 + 2))"\r');
          await see('full-42');
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }

        test('while there is no network keeps its lines', () async {
          await fillScreen();
          final before = screen();
          relay.down = true;
          terminal.resize(100, 14);
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          terminal.resize(100, 30);
          relay.down = false;
          await type('echo "next-\$((40 + 2))"\r');
          await see('next-42');
          final lines = screen().split('\n').map((l) => l.trimRight()).toList();
          final full = lines.indexOf('full-42');
          expect(lines.sublist(full - 5, full), ['7036', '7037', '7038', '7039', '7040']);
          expect(lines[full + 1], contains('echo "next-'));
          expect(lines[full + 2], 'next-42');
          expect(before, contains('7020'));
          expect(screen(), contains('7020'));
        });

        for (final (rows, pause) in const [(29, 0), (20, 0), (20, 5), (14, 30)]) {
          test('to $rows rows for $pause ms, shows what the server has', () async {
            await fillScreen();
            terminal.resize(100, rows);
            await Future<void>.delayed(Duration(milliseconds: pause));
            terminal.resize(100, 30);
            await Future<void>.delayed(const Duration(seconds: 1));
            final shown = screen();
            terminal.resize(101, 30);
            await Future<void>.delayed(const Duration(seconds: 1));
            String trimmed(String text) => text.split('\n').map((l) => l.trimRight()).join('\n');
            expect(trimmed(shown), trimmed(screen()));
          });
        }
      });

      test(
        'a server that no longer hears us is noticed, and is asked from a new port',
        () async {
          await open();
          await type('while sleep 0.2; do date +%N; done\r');
          await Future<void>.delayed(const Duration(seconds: 2));
          final clients = relay.clients;
          relay.deafServer = true;
          await type('\x03');
          await until(() => session.silence != null, 'the notice', terminal, seconds: 12);
          await until(() => relay.clients > clients, 'a new port', terminal, seconds: 12);
          relay.deafServer = false;
          await until(() => session.silence == null, 'the end of the notice', terminal);
          await type('echo "back-\$((40 + 2))"\r');
          await see('back-42');
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );

      test('an old datagram sent again does not pass for a server that answers', () async {
        await open();
        final clients = relay.clients;
        relay.down = true;
        final replays = Timer.periodic(const Duration(seconds: 1), (_) => relay.replay());
        addTearDown(replays.cancel);
        await until(() => session.silence != null, 'the notice', terminal, seconds: 12);
        await until(() => relay.clients > clients, 'a new port', terminal, seconds: 12);
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a quiet session is not taken for a silent one', () async {
        await open();
        final clients = relay.clients;
        await Future<void>.delayed(const Duration(seconds: 16));
        expect(silences, 0);
        expect(relay.clients, clients);
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('a changed client port', () async {
        await open();
        for (var i = 0; i < 3; i++) {
          await relay.move();
          await type('echo "moved-\$(($i + 100))"\r');
          await see('moved-${i + 100}', seconds: 5);
        }
      });

      test('on a slow network, typing shows before the server answers, and a password never does', () async {
        await open(delay: const Duration(milliseconds: 200));
        await type('echo ready\r');
        await see('ready\n');
        await Future<void>.delayed(const Duration(milliseconds: 900));
        await type('e');
        await Future<void>.delayed(const Duration(milliseconds: 900));
        relay.down = true;
        terminal.textInput('cho');
        expect(terminal.buffer.currentLine.getText().trimRight(), endsWith('echo'));
        terminal.textInput('\x7f');
        expect(terminal.buffer.currentLine.getText().trimRight(), endsWith('ech'));
        relay.down = false;
        terminal.textInput('o; read -s -p Password: x; echo "[\$x]"\r');
        await see('Password:', seconds: 20);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        await type('secret');
        for (var i = 0; i < 20; i++) {
          expect(terminal.buffer.currentLine.getText().trimRight(), endsWith('Password:'));
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        terminal.textInput('\r');
        await see('[secret]');
      });

      for (final (name, between) in const [('at once', ''), ('later', 'echo; sleep 1; ')]) {
        test('a password asked for $name after a single key never shows', () async {
          await open(delay: const Duration(milliseconds: 150));
          await type('read -n1 -p "Go? " a; ${between}read -s -p " Password: " p; echo "[\$p]"\r');
          await see('\nGo?');
          await Future<void>.delayed(const Duration(milliseconds: 600));
          await type('y');
          await see(between.isEmpty ? 'Go? y Password:' : '\n Password:');
          await Future<void>.delayed(const Duration(milliseconds: 200));
          for (final key in 'hunter2'.split('')) {
            terminal.textInput(key);
            for (var i = 0; i < 6; i++) {
              expect(terminal.buffer.currentLine.getText().trimRight(), endsWith('Password:'));
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
          }
          terminal.textInput('\r');
          await see('[hunter2]');
        });
      }
    });
  });
}
