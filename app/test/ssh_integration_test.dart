// SSH against a real OpenSSH server. scripts/verify.sh starts a throwaway
// server (the `openssh` stage of scripts/toolchain/Dockerfile), generates
// keys, and passes them in the environment. Without that environment these
// tests are skipped, unless TILDECK_REQUIRE_SSH_TESTS is set, which makes a
// missing server a failure so verify can never pass without running them.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/autocomplete.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/silence_watch.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

import 'own_vault_support.dart';
import 'test_secrets.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];
final key = env['TILDECK_TEST_SSH_KEY'];
final encryptedKey = env['TILDECK_TEST_SSH_KEY_ENCRYPTED'];
final keyPassphrase = env['TILDECK_TEST_SSH_KEY_PASSPHRASE'];

/// Records every host key prompt and answers with [answer].
class PromptLog {
  PromptLog([this.answer = true]);
  final bool answer;
  final statuses = <HostKeyStatus>[];

  Future<bool> call({
    required ConnectionTarget target,
    required KnownHost presented,
    required HostKeyStatus status,
    KnownHost? previous,
  }) async {
    statuses.add(status);
    return answer;
  }
}

Future<ConnectProblem?> problemOf(Future<Object?> attempt) async {
  try {
    await attempt;
    return null;
  } on ConnectException catch (e) {
    return e.problem;
  }
}

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('SSH', skip: skip, () {
    setUpAll(() {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
    });

    ConnectionTarget target({String? pass, String? privateKey, String? passphrase}) => ConnectionTarget(
      host: host!,
      port: port,
      username: user,
      password: pass,
      privateKey: privateKey,
      passphrase: passphrase,
    );

    test('password sign-in asks to trust a new host once, then remembers it', () async {
      final connector = SshConnector(knownHosts: MemoryKnownHosts());
      final prompts = PromptLog();

      final first = await connector.connect(target(pass: password), promptHostKey: prompts.call);
      expect(utf8.decode(await first.run('echo tildeck-ok')).trim(), 'tildeck-ok');
      first.close();
      expect(prompts.statuses, [HostKeyStatus.unknown]);

      final second = await connector.connect(target(pass: password), promptHostKey: prompts.call);
      second.close();
      expect(prompts.statuses, [HostKeyStatus.unknown], reason: 'a trusted key connects without asking');
    });

    group('a password that belongs to one server', () {
      const another = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:another');

      Future<(MemoryKnownHosts, KnownHost)> trusting() async {
        final known = MemoryKnownHosts();
        final client = await SshConnector(
          knownHosts: known,
        ).connect(target(pass: password), promptHostKey: PromptLog().call);
        client.close();
        return (known, (await known.keyOf(target()))!);
      }

      ConnectionTarget withOwn(OwnServerKey own, {String? pass, String? privateKey, void Function(KnownHost)? then}) =>
          target().signingInWith(
            LoginDetails(username: user, password: pass, privateKey: privateKey, ownServerKey: own, onSignedIn: then),
          );

      test('is not sent to another one, although that one is trusted', () async {
        final (known, _) = await trusting();
        final log = ConnectionLog(), prompts = PromptLog(false), own = OwnServerKey(another);
        final problem = await problemOf(
          SshConnector(knownHosts: known).connect(
            withOwn(own, pass: password),
            promptHostKey: prompts.call,
            log: log,
          ),
        );
        expect(problem, ConnectProblem.hostKeyRejected);
        expect(prompts.statuses, [HostKeyStatus.changed]);
        expect(log.entries.where((entry) => entry.step == LogStep.trySavedPassword), isEmpty);
        expect(own.accepted, another);
      });

      test('is sent once the user accepts it, and the next connection does not ask', () async {
        final (known, server) = await trusting();
        final prompts = PromptLog(), own = OwnServerKey(another), signedIn = <KnownHost>[];
        final mine = withOwn(own, pass: password, then: signedIn.add);
        for (var i = 0; i < 2; i++) {
          final client = await SshConnector(knownHosts: known).connect(mine, promptHostKey: prompts.call);
          client.close();
        }
        expect(prompts.statuses, [HostKeyStatus.changed]);
        expect([for (final key in signedIn) key.fingerprint], [server.fingerprint, server.fingerprint]);
        expect(own.accepted?.fingerprint, server.fingerprint);
      });

      test('needs no question at an address that nobody trusted yet', () async {
        final (_, server) = await trusting();
        final prompts = PromptLog(false);
        final client = await SshConnector(
          knownHosts: MemoryKnownHosts(),
        ).connect(withOwn(OwnServerKey(server), pass: password), promptHostKey: prompts.call);
        client.close();
        expect(prompts.statuses, isEmpty);
      });

      test('does not matter for a key, which only signs', () async {
        final (known, _) = await trusting();
        final prompts = PromptLog(false), own = OwnServerKey(another);
        final client = await SshConnector(
          knownHosts: known,
        ).connect(withOwn(own, privateKey: key), promptHostKey: prompts.call);
        client.close();
        expect((prompts.statuses.isEmpty, own.accepted), (true, another));
      });
    });

    test('the key exchange is the post-quantum one, unless it is turned off', () async {
      Future<String> agreed({required bool postQuantum}) async {
        final log = ConnectionLog();
        final connector = SshConnector(knownHosts: MemoryKnownHosts())..postQuantum = () => postQuantum;
        final client = await connector.connect(
          target(pass: password),
          promptHostKey: PromptLog().call,
          log: log,
        );
        addTearDown(client.close);
        expect(utf8.decode(await client.run('echo tildeck-ok')).trim(), 'tildeck-ok');
        return log.entries.singleWhere((entry) => entry.step == LogStep.keyExchange).detail;
      }

      expect(await agreed(postQuantum: true), 'mlkem768x25519-sha256');
      expect(await agreed(postQuantum: false), 'curve25519-sha256');
    });

    test('a wrong password is an authentication failure', () async {
      final connector = SshConnector(knownHosts: MemoryKnownHosts());
      expect(
        await problemOf(connector.connect(target(pass: 'not-the-password'), promptHostKey: PromptLog().call)),
        ConnectProblem.authFailed,
      );
    });

    test('private key sign-in', () async {
      final connector = SshConnector(knownHosts: MemoryKnownHosts());
      final client = await connector.connect(target(privateKey: key), promptHostKey: PromptLog().call);
      expect(utf8.decode(await client.run('whoami')).trim(), user);
      client.close();
    });

    test('an encrypted key needs its passphrase, and the right one', () async {
      final connector = SshConnector(knownHosts: MemoryKnownHosts());
      expect(
        await problemOf(connector.connect(target(privateKey: encryptedKey), promptHostKey: PromptLog().call)),
        ConnectProblem.keyPassphraseRequired,
      );
      expect(
        await problemOf(
          connector.connect(
            target(privateKey: encryptedKey, passphrase: 'wrong'),
            promptHostKey: PromptLog().call,
          ),
        ),
        ConnectProblem.keyPassphraseWrong,
      );
      final client = await connector.connect(
        target(privateKey: encryptedKey, passphrase: keyPassphrase),
        promptHostKey: PromptLog().call,
      );
      client.close();
    });

    test('a changed host key is never accepted silently, and refusing it cancels the connection', () async {
      final store = MemoryKnownHosts();
      await store.trustOwn(
        host!,
        port,
        const KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:not-the-real-key-at-all-aaaaaaaaaaaaaaaaaaaa'),
      );
      final refuse = PromptLog(false);
      expect(
        await problemOf(SshConnector(knownHosts: store).connect(target(pass: password), promptHostKey: refuse.call)),
        ConnectProblem.hostKeyRejected,
      );
      expect(refuse.statuses, [HostKeyStatus.changed]);

      // Replacing the key on purpose connects and trusts the new key.
      final accept = PromptLog();
      final client = await SshConnector(knownHosts: store).connect(target(pass: password), promptHostKey: accept.call);
      client.close();
      expect(accept.statuses, [HostKeyStatus.changed]);
    });

    test('the time a user takes to check the host key does not end the connection', () async {
      final connector = SshConnector(knownHosts: MemoryKnownHosts(), timeout: const Duration(seconds: 3));
      final client = await connector.connect(
        ConnectionTarget(host: host!, port: port, username: user, password: password),
        promptHostKey: ({required target, required presented, required status, previous}) =>
            Future.delayed(const Duration(seconds: 4), () => true),
      );
      expect(client.isClosed, isFalse);
      client.close();
    });

    test('a closed port is unreachable', () async {
      final connector = SshConnector(knownHosts: MemoryKnownHosts(), timeout: const Duration(seconds: 5));
      final closed = ConnectionTarget(host: host!, port: 1, username: user, password: password);
      expect(
        await problemOf(connector.connect(closed, promptHostKey: PromptLog().call)),
        anyOf(ConnectProblem.unreachable, ConnectProblem.timeout),
      );
    });

    test('a terminal session runs an interactive shell', () async {
      final session = TerminalSession(target(pass: password));
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));

      await _until(() => session.state == SessionState.connected);
      // scripts/verify.sh gives the server a banner with a color escape in it.
      expect(session.terminal.buffer.lines[0].getText().trimRight(), 'Tildeck test server: authorized use only');
      expect(session.terminal.buffer.lines[0].getForeground(25), 0, reason: 'no color from the banner');
      session.terminal.textInput('echo "tildeck-$port-shell"\r');
      await _until(() => session.terminal.buffer.getText().contains('tildeck-$port-shell\n'));

      session.terminal.textInput('exit\r');
      await _until(() => session.state == SessionState.closed);
      expect(session.problem, isNull, reason: 'a shell that exits is a normal close');
    });

    test("the host's terminal type reaches the shell as TERM", () async {
      final session = TerminalSession(
        ConnectionTarget(host: host!, port: port, username: user, password: password, terminalType: 'vt220'),
      );
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.state == SessionState.connected);
      session.terminal.textInput(
        r'echo "term=$TERM"'
        '\r',
      );
      await _until(() => session.terminal.buffer.getText().contains('term=vt220\n'));
      session.disconnect();
    });

    test("the server's system is read once, beside the shell, for the host's mark", () async {
      final found = <HostOs>[];
      final session = TerminalSession(target(pass: password))..onOsDetected = found.add;
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => found.isNotEmpty);
      // The test server is linuxserver/openssh-server, built on Alpine.
      expect(found, [HostOs.alpine]);
      expect(session.os, HostOs.alpine);
      expect(session.terminal.buffer.getText(), isNot(contains('os-release')), reason: 'nothing typed in the shell');
      session.disconnect();
    });

    test('a session closed while it waits for the user stays closed', () async {
      final asked = Completer<void>();
      final answer = Completer<bool>();
      final session = TerminalSession(target(pass: password));
      addTearDown(session.dispose);
      final knownHosts = MemoryKnownHosts();
      final started = session.start(SshConnector(knownHosts: knownHosts), ({
        required target,
        required presented,
        required status,
        previous,
      }) {
        asked.complete();
        return answer.future;
      });
      await asked.future;
      session.disconnect();
      answer.complete(true);
      await started;
      expect(session.state, SessionState.closed);
      expect(session.wasConnected, isFalse);
      expect(await knownHosts.lookupOwn(host!, port), isNull, reason: 'a late answer trusts nothing');
    });

    test('a connection that drops is told apart from a shell that exits', () async {
      final session = TerminalSession(target(pass: password));
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.state == SessionState.connected);
      // The server's process for this connection dies: no exit status comes.
      session.terminal.textInput('kill -9 \$PPID\r');
      await _until(() => session.state == SessionState.closed);
      expect(session.problem, ConnectProblem.disconnected);
      expect(session.wasConnected, isTrue);
    });

    test('a server that stops answering is noticed, and a quiet one is not', () async {
      final relay = await _Relay.to(host!, port);
      addTearDown(relay.close);
      final session = TerminalSession(
        ConnectionTarget(host: '127.0.0.1', port: relay.port, username: user, password: password),
      )..autoReconnect = false;
      addTearDown(session.dispose);
      final connector = SshConnector(knownHosts: MemoryKnownHosts())
        ..keepAlive = () => const Duration(milliseconds: 300);
      unawaited(session.start(connector, PromptLog().call));
      await _until(() => session.state == SessionState.connected);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(session.state, SessionState.connected);
      expect(session.latency!.value, isNotNull);
      relay.frozen = true;
      await _until(() => session.state == SessionState.closed);
      expect(session.latency, isNull);
      expect(session.problem, ConnectProblem.disconnected);
    });

    test('after sleep, a connection that no longer answers closes at once, and a live one stays', () async {
      final relay = await _Relay.to(host!, port);
      addTearDown(relay.close);
      TerminalSession session(String host, int port) {
        final session = TerminalSession(ConnectionTarget(host: host, port: port, username: user, password: password))
          ..autoReconnect = false;
        addTearDown(session.dispose);
        unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
        return session;
      }

      final dead = session('127.0.0.1', relay.port), alive = session(host!, port);
      await _until(() => dead.state == SessionState.connected && alive.state == SessionState.connected);
      expect(await SilenceWatch.closeSilent(within: const Duration(seconds: 2)), isFalse);
      relay.frozen = true;
      expect(await SilenceWatch.closeSilent(within: const Duration(seconds: 2)), isTrue);
      await _until(() => dead.state == SessionState.closed);
      expect((dead.problem, alive.state), (ConnectProblem.disconnected, SessionState.connected));
    });

    test('fast output does not hold the app up', () async {
      final session = TerminalSession(target(pass: password))..readsServerHistory = false;
      addTearDown(session.dispose);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.state == SessionState.connected);
      final time = Stopwatch()..start();
      var longest = Duration.zero;
      var last = time.elapsed;
      final timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
        final now = time.elapsed;
        if (now - last > longest) longest = now - last;
        last = now;
      });
      addTearDown(timer.cancel);
      session.run(r'yes | head -c 5M; echo end-$((40 + 2))');
      await _until(() => session.terminal.buffer.getText().contains('end-42'));
      expect(longest, lessThan(const Duration(seconds: 1)));
    });

    test('suggestions come from the server history, and a password prompt is answered', () async {
      final setup = await SshConnector(
        knownHosts: MemoryKnownHosts(),
      ).connect(target(pass: password), promptHostKey: PromptLog().call);
      await setup.run(r'printf "uptime\nls -la /var/log\nls -la /var/log\n" > ~/.bash_history');
      setup.close();

      final session = TerminalSession(target(pass: password));
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.history.contains('ls -la /var/log'));
      expect(session.history.where((c) => c == 'ls -la /var/log'), hasLength(1));

      // Typed, completed from the history, and run.
      session.terminal.textInput('ls -la /var/l');
      expect(suggest(session.line.line!, session.history).first.command, 'ls -la /var/log');
      session.complete('ls -la /var/log');
      session.terminal.textInput('\r');
      await _until(() => session.terminal.buffer.getText().contains('total '));

      // A prompt that asks for a password gets the session's password.
      session.terminal.textInput(
        r'printf "Password: "; read -rs x; echo; echo "got:$x"'
        '\r',
      );
      await _until(() => session.atPasswordPrompt);
      session.fillPassword();
      await _until(() => session.terminal.buffer.getText().contains('got:$password'));
    });

    test('files are suggested from the folder the shell is in, over the same connection', () async {
      final session = TerminalSession(target(pass: password));
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.state == SessionState.connected);
      session.run(
        r'mkdir -p "/tmp/words/my files" && cd /tmp/words && touch "report \$1.txt" "my files/inner.txt" '
        r'&& printf "PS1=\47here> \47\n" > rc && exec bash --noprofile --rcfile rc',
      );
      await _until(() => session.terminal.buffer.getText().trimRight().endsWith('here>'));

      Future<List<String>> suggested(String typed) async {
        session.terminal.textInput(typed);
        var found = const <String>[];
        await _until(() {
          found = [for (final s in session.wordSuggestions(session.commandLine.text ?? '')) s.command];
          return found.isNotEmpty;
        });
        return found;
      }

      expect(await suggested('cat rep'), [r'cat report\ \$1.txt']);
      session.terminal.textInput('\x15');
      expect(await suggested('cat my'), [r'cat my\ files/']);
      session.complete(r'cat my\ files/');
      expect(await suggested('in'), [r'cat my\ files/inner.txt']);
      session.terminal.textInput('\x15');
      expect(await suggested('cat /etc/pass'), contains('cat /etc/passwd'));
      session.terminal.textInput('\x15');
      session.run('cd "my files"');
      await _until(() => session.terminal.buffer.getText().trimRight().endsWith('here>'));
      expect(await suggested('cat ./in'), ['cat ./inner.txt']);
    });

    test('files are suggested from the shell in front, and from folders with any name', () async {
      final session = TerminalSession(
        ConnectionTarget(host: host!, port: port, username: user, password: password, charset: TerminalCharset.latin1),
      );
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.state == SessionState.connected);
      Future<void> run(String command) async {
        session.run(command);
        await _until(() => session.terminal.buffer.getText().trimRight().endsWith('here>'));
        session.terminal.write('\r\n');
      }

      Future<List<String>> suggested(String line) async {
        var found = const <String>[];
        await _until(() {
          found = [for (final s in session.wordSuggestions(line)) s.command];
          return found.isNotEmpty;
        });
        return found;
      }

      await run(
        'set +H\n'
        r'''mkdir -p /tmp/front/inner "/tmp/front/$(printf 'it\47s\351\\!')" && cd /tmp/front && touch outer.txt '''
        r'''inner/deep.txt && (cd it* && touch kept.txt) && printf 'PS1="here> "\n' > rc && exec bash --noprofile --rcfile rc''',
      );
      expect(await suggested('cat out'), ['cat outer.txt']);
      expect(await suggested("cat \"/tmp/front/it's\u00e9\\\\!/k"), ["cat \"/tmp/front/it's\u00e9\\\\!/kept.txt\""]);
      await run('bash --noprofile --rcfile rc');
      await run('cd inner');
      expect(await suggested('cat de'), ['cat deep.txt']);
      session.run('sleep 60');
      await _until(() => session.terminal.buffer.getText().contains('sleep 60'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      session.wordSuggestions('cat de');
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(session.wordSuggestions('cat de'), isEmpty, reason: 'another program has the terminal');
    });

    test('environment variables reach the shell, and a refused one does not stop it', () async {
      final session = TerminalSession(
        ConnectionTarget(
          host: host!,
          port: port,
          username: user,
          password: password,
          // The server accepts only TILDECK_*: the other one is refused and skipped.
          environment: const {'NOT_ACCEPTED': 'x', 'TILDECK_GREETING': 'shalom-42'},
          startupCommand: 'echo "env:\$TILDECK_GREETING"',
        ),
      );
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      await _until(() => session.terminal.buffer.getText().contains('env:shalom-42\n'));
    });

    test('a startup snippet runs when the shell opens, and a snippet runs line by line', () async {
      final session = TerminalSession(
        target(pass: password).withStartupCommand('X=\$((40 + 2))\necho "startup-\$X"\n\n'),
      );
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));

      await _until(() => session.terminal.buffer.getText().contains('startup-42\n'));
      session.run('cd /tmp\r\npwd');
      await _until(() => session.terminal.buffer.getText().contains('/tmp\n'));
    });

    test('typed commands are remembered as the shell shows them, and hidden input never', () async {
      final ran = <String>[];
      final session = TerminalSession(target(pass: password).withStartupCommand('echo startup'))
        ..runOnce = 'echo "once-\$((40 + 2))"'
        ..onCommand = ran.add;
      addTearDown(session.dispose);
      session.terminal.resize(100, 30);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), PromptLog().call));
      String screen() => session.terminal.buffer.getText();
      await _until(() => screen().contains('once-42\n'));
      expect(screen(), isNot(contains('startup')), reason: 'one command, in place of the startup one');
      ran.clear();

      Future<void> type(String keys) async {
        for (final key in keys.split('')) {
          session.terminal.textInput(key);
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }

      await type('echo "typed-\$((1 + 1))"\r');
      await _until(() => screen().contains('typed-2\n'));
      await type('read -s hidden; echo "read-\$((2 + 1))"\r');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final secret = testSecret();
      await type('$secret\r');
      await _until(() => screen().contains('read-3\n'));
      await type('pwd\r');
      await _until(() => ran.contains('pwd'));
      expect(ran.any((c) => c.contains(secret)), isFalse);
      expect(ran, ['echo "typed-\$((1 + 1))"', 'read -s hidden; echo "read-\$((2 + 1))"', 'pwd']);
    });
  });
}

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 15)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not met within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

class _Relay {
  _Relay._(this._server);

  final ServerSocket _server;
  final _sockets = <Socket>[];
  bool frozen = false;

  int get port => _server.port;

  static Future<_Relay> to(String host, int port) async {
    final relay = _Relay._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    relay._server.listen((client) async {
      final server = await Socket.connect(host, port);
      relay._sockets.addAll([client, server]);
      for (final (from, to) in [(client, server), (server, client)]) {
        from.listen((data) => relay.frozen ? null : to.add(data), onDone: to.destroy, onError: (_) => to.destroy());
      }
    });
    return relay;
  }

  Future<void> close() async {
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}
