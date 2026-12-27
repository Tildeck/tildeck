import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/relay.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_line.dart' show screenOf;
import 'own_vault_support.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];
final syncServer = env['TILDECK_TEST_RELAY_SERVER'];

SyncAccount account({String? server}) => SyncAccount(
  server: server ?? syncServer!,
  email: 'relay@example.com',
  deviceId: env['TILDECK_TEST_RELAY_DEVICE']!,
  deviceName: 'Laptop',
  token: env['TILDECK_TEST_RELAY_TOKEN']!,
);

RelayRoute route({String? server, String? agentId}) => RelayRoute(
  agentId: agentId ?? env['TILDECK_TEST_RELAY_AGENT']!,
  name: 'Test network',
  account: account(server: server),
);

ConnectionTarget machine({RelayRoute? through, int? at}) =>
    ConnectionTarget(host: host!, port: at ?? port, username: user, password: password, relay: through ?? route());

Future<bool> trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

SshConnector connector() => SshConnector(knownHosts: MemoryKnownHosts());

Future<SSHClient> connect([ConnectionTarget? target]) async {
  final client = await connector().connect(target ?? machine(), promptHostKey: trust);
  addTearDown(client.close);
  return client;
}

Future<void> until(bool Function() condition, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 60));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('not in time: $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

class CutLine {
  CutLine._(this._server, Uri target) {
    _server.listen((near) async {
      near.done.ignore();
      try {
        final far = await Socket.connect(target.host, target.port);
        far.done.ignore();
        _sockets.addAll([near, far]);
        near.listen(far.add, onDone: far.destroy, onError: (_) => far.destroy());
        far.listen(near.add, onDone: near.destroy, onError: (_) => near.destroy());
      } on SocketException {
        near.destroy();
      }
    });
  }

  static Future<CutLine> to(Uri target) async =>
      CutLine._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), target);

  final ServerSocket _server;
  final _sockets = <Socket>[];

  String get address => 'http://127.0.0.1:${_server.port}';

  void cut() {
    for (final socket in _sockets) {
      socket.destroy();
    }
    _sockets.clear();
  }

  Future<void> close() async {
    cut();
    await _server.close();
  }
}

void main() {
  final skip = syncServer == null && env['TILDECK_REQUIRE_SSH_TESTS'] == null
      ? 'no test relay in the environment'
      : null;

  group('through a real server and agent', skip: skip, () {
    setUpAll(() {
      if (syncServer == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test relay was provided.');
    });

    test('a command runs on the machine, and its key is known under the agent', () async {
      final keys = MemoryKnownHosts();
      final client = await SshConnector(knownHosts: keys).connect(machine(), promptHostKey: trust);
      addTearDown(client.close);
      expect(utf8.decode(await client.run('echo through-the-agent')).trim(), 'through-the-agent');
      expect(await keys.lookupOwn(machine().knownAs, port), isNotNull);
      expect(await keys.lookupOwn(host!, port), isNull);
    });

    test('files go up and come back unchanged', () async {
      final sftp = await (await connect()).sftp();
      final sent = Uint8List.fromList([for (var i = 0; i < 5 * 1024 * 1024; i++) (i * 31 + i ~/ 977) % 256]);
      const path = '/config/through-the-relay';
      final up = await sftp.open(path, mode: SftpFileOpenMode.create | SftpFileOpenMode.write);
      await up.write(Stream.value(sent)).done;
      await up.close();
      final down = await sftp.open(path);
      expect(listEquals(await down.readBytes(), sent), isTrue);
      await down.close();
      await sftp.remove(path);
    });

    test('a port forward runs inside the connection', () async {
      final active = await startForward(
        PortForwardEntry(id: 'f', name: 'sshd', hostId: 'h', bindPort: 0, destHost: '127.0.0.1', destPort: 2222),
        await connect(),
      );
      addTearDown(active.stop);
      final socket = await Socket.connect('127.0.0.1', active.boundPort);
      addTearDown(socket.destroy);
      expect(utf8.decode(await socket.first.timeout(const Duration(seconds: 20))), startsWith('SSH-2.0-'));
    });

    test('a machine behind the first one is reached inside its connection', () async {
      final client = await connect(
        ConnectionTarget(host: '127.0.0.1', port: 2222, username: user, password: password, jump: machine()),
      );
      expect(utf8.decode(await client.run('echo hopped')).trim(), 'hopped');
    });

    test('an address that is not on the list is refused by the agent', () async {
      await expectLater(
        connect(machine(at: 2299)),
        throwsA(
          isA<ConnectException>()
              .having((e) => e.problem, 'problem', ConnectProblem.relayNotAllowed)
              .having((e) => e.via, 'via', 'Test network'),
        ),
      );
    });

    test('an agent that the account does not have is told so', () async {
      await expectLater(
        connect(machine(through: route(agentId: 'no-such-agent'))),
        throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', ConnectProblem.relayMissing)),
      );
    });

    test('a terminal comes back after the line to the server was cut', () async {
      final line = await CutLine.to(Uri.parse(syncServer!));
      addTearDown(line.close);
      final session = TerminalSession(machine(through: route(server: line.address)));
      addTearDown(session.dispose);
      unawaited(session.start(connector(), trust));
      await until(() => session.state == SessionState.connected, 'the first shell');
      line.cut();
      await until(() => session.state != SessionState.connected, 'the drop');
      expect(session.problem, ConnectProblem.disconnected);
      await until(() => session.state == SessionState.connected, 'the second shell');
      session.run('echo back-\$((40 + 2))');
      await until(() => screenOf(session).contains('back-42'), 'the output of the second shell');
    });

    test('a device that is signed out is cut off, and does not try again', () async {
      final session = TerminalSession(machine());
      addTearDown(session.dispose);
      unawaited(session.start(connector(), trust));
      await until(() => session.state == SessionState.connected, 'the shell');
      final here = account();
      await SyncServer(here.server).revoke(here.token, here.deviceId);
      await until(() => session.state == SessionState.closed, 'the end of the session');
      expect(session.problem, ConnectProblem.relayRefused);
      expect(session.problemVia, Uri.parse(syncServer!).host);
      expect(session.reconnection.waiting, isNull);
      await expectLater(
        connect(),
        throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', ConnectProblem.relayRefused)),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
