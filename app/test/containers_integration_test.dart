import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/containers.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/shared_connection.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_SSH_HOST'];

ConnectionTarget _target({String? startupCommand}) => ConnectionTarget(
  host: _host!,
  port: int.tryParse(_env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222,
  username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
  password: _env['TILDECK_TEST_SSH_PASSWORD'],
  startupCommand: startupCommand,
);

Future<bool> _trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

Future<void> _until(bool Function() done, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 25));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

String _screen(TerminalSession session) => session.terminal.buffer.getText();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final skip = _host == null && _env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server' : null;

  group('containers of a server', skip: skip, () {
    late TerminalSession origin;
    final watcher = Object();

    Future<TerminalSession> connect({String? startupCommand}) async {
      final session = TerminalSession(_target(startupCommand: startupCommand))..os = HostOs.alpine;
      addTearDown(session.dispose);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
      await _until(() => session.usage != null, 'the readings');
      return session;
    }

    Future<void> makeDocker(String state) =>
        origin.client!.run('set -- \$SSH_CONNECTION; echo $state > /tmp/docker-\$2');

    Future<ContainerMonitor> list() async {
      final monitor = origin.containers!..watch(watcher);
      await _until(() => monitor.containers != null, 'the containers');
      return monitor;
    }

    ServerContainer web(ContainerMonitor monitor) =>
        monitor.containers!.firstWhere((container) => container.name == 'web');

    TerminalSession tabOf(ServerContainer container, ContainerView view) {
      final tab = TerminalSession(
        origin.target.withoutMosh(),
        container: (origin: origin, command: dockerCommand(origin.containers!.access, view.argumentsFor(container.id))),
      );
      addTearDown(tab.dispose);
      unawaited(tab.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
      return tab;
    }

    Future<TerminalSession> open(ServerContainer container, ContainerView view) async {
      final tab = tabOf(container, view);
      await _until(() => tab.state == SessionState.connected, 'the tab of the container');
      return tab;
    }

    setUp(() async {
      if (_host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
      origin = await connect();
    });

    test('are listed with what they use, stopped, and started', () async {
      final monitor = await list();
      expect(web(monitor).project, 'shop');
      await _until(() => monitor.loads.isNotEmpty, 'the numbers');
      expect(monitor.loads[web(monitor).id]!.memory, greaterThan(0));
      expect((await monitor.act(web(monitor), ContainerAction.stop)).$1, ActionOutcome.done);
      await _until(() => web(monitor).state == ContainerState.stopped, 'the stop');
      expect(monitor.containers!.firstWhere((container) => container.name == 'plain').state, ContainerState.running);
      expect((await monitor.act(web(monitor), ContainerAction.start)).$1, ActionOutcome.done);
      await _until(() => web(monitor).state == ContainerState.running, 'the start');
    });

    test('are not shown to a user whom Docker and sudo refuse, nor when Docker is off', () async {
      await makeDocker('off');
      final monitor = origin.containers!..watch(watcher);
      await _until(() => monitor.problem != null, 'the message of Docker');
      expect(monitor.problem, contains('Cannot connect'));
      monitor.unwatch(watcher);
      await makeDocker('denied');
      monitor.watch(watcher);
      await _until(() => monitor.refused, 'the refusal');
    });

    test('that do not answer leave the numbers of the server alone', () async {
      await makeDocker('stuck');
      final monitor = origin.containers!..watch(watcher);
      final usage = origin.usage!..watch(watcher, UsagePart.containers);
      await Future<void>.delayed(const Duration(seconds: 12));
      expect(usage.cpu, isNotNull);
      expect(usage.ended, isFalse);
      await _until(() => monitor.problem != null, 'the end of the wait');
      expect(monitor.problem, isEmpty);
    });

    test('open a terminal inside on the same connection, without what belongs to the server', () async {
      final signedIn = origin.client;
      final shell = await open(web(await list()), ContainerView.shell);
      expect(shell.client, isNull);
      expect((shell.isSsh, shell.autocomplete, shell.offersPasswords), (false, false, false));
      expect(shell.usage, same(origin.usage));
      shell.run(r'echo inside $TILDECK_INSIDE');
      await _until(() => _screen(shell).contains('inside web'), 'the answer of the shell');
      shell.run('exit');
      await _until(() => shell.state == SessionState.closed, 'the end of the shell');
      expect((shell.problem, shell.reconnecting), (null, false));
      unawaited(shell.reconnect());
      await _until(() => shell.state == SessionState.connected, 'the shell again');
      expect(origin.client, same(signedIn));
    });

    test('never get the startup command of the host', () async {
      origin.disconnect();
      origin = await connect(startupCommand: 'echo startup of the host');
      final shell = await open(web(await list()), ContainerView.shell);
      shell.run('echo rea""dy');
      await _until(() => _screen(shell).contains('ready'), 'the answer of the shell');
      expect(_screen(shell), isNot(contains('startup of the host')));
    });

    test('go on writing their log after the first terminal closed, and let go of the connection at the end', () async {
      final logs = await open(web(await list()), ContainerView.logs);
      await _until(() => _screen(logs).trim().isNotEmpty, 'the log');
      final client = origin.client!;
      origin.disconnect();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect((client.isClosed, logs.state), (false, SessionState.connected));
      logs.disconnect();
      await _until(() => client.isClosed, 'the connection to close');
      await logs.reconnect();
      expect((logs.state, logs.problem), (SessionState.closed, ConnectProblem.disconnected));
    });

    test('close in any order beside open files', () async {
      final container = web(await list());
      final first = await open(container, ContainerView.logs), second = await open(container, ContainerView.shell);
      final client = origin.client!;
      final sftp = await openSftpOn(client);
      holdConnection(client);
      first.disconnect();
      origin.disconnect();
      second.disconnect();
      expect(await sftp.absolute('.'), isNotEmpty);
      releaseConnection(client);
      await _until(() => client.isClosed, 'the connection to close');
    });

    for (final (moment, wait) in [('before', false), ('while', true)]) {
      test('a tab whose terminal closes $moment its channel opens does not stay behind', () async {
        final container = web(await list());
        final client = origin.client!;
        final tab = tabOf(container, ContainerView.logs);
        if (wait) await Future<void>.delayed(Duration.zero);
        expect(tab.state, SessionState.connecting);
        origin.disconnect();
        await _until(() => tab.state == SessionState.closed, 'the tab to end');
        await _until(() => client.isClosed, 'the connection to close');
      });
    }

    test('say it when the server gives no more channels, and leave the readings alone', () async {
      final monitor = await list();
      final client = origin.client!;
      var filled = 0;
      try {
        for (; filled < 40; filled++) {
          await client.execute('sleep 60');
        }
      } on SSHChannelOpenError catch (_) {}
      expect(filled, lessThan(40), reason: 'the server has a limit');
      expect((await monitor.act(web(monitor), ContainerAction.stop)).$1, ActionOutcome.noChannel);
      final tab = tabOf(web(monitor), ContainerView.logs);
      await _until(() => tab.state == SessionState.closed, 'the refusal');
      expect(tab.problem, ConnectProblem.noFreeChannel);
      expect((origin.usage!.ended, monitor.problem), (false, null));
    });

    test('are followed again after the terminal connected again', () async {
      final logs = await open(web(await list()), ContainerView.logs);
      await _until(() => _screen(logs).trim().isNotEmpty, 'the log');
      final before = origin.client;
      unawaited(origin.reconnect());
      await _until(() => origin.client != null && origin.client != before, 'the new connection');
      await _until(() => origin.containers != null, 'the readings of the new connection');
      expect((logs.state, logs.usage, logs.containers), (SessionState.connected, null, null));
      logs.disconnect();
      unawaited(logs.reconnect());
      await _until(() => logs.state == SessionState.connected, 'the log again');
      expect((logs.usage, logs.containers), (origin.usage, origin.containers));
    });
  });
}
