// Port forwarding against the throwaway OpenSSH server of
// scripts/verify.sh --area app (see ssh_integration_test.dart for the
// environment). Skipped without it, unless TILDECK_REQUIRE_SSH_TESTS is set.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/models.dart';

import 'own_vault_support.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];

Future<SSHClient> connect() => SshConnector(knownHosts: MemoryKnownHosts()).connect(
  ConnectionTarget(host: host!, port: port, username: user, password: password),
  promptHostKey: ({required target, required presented, required status, previous}) async => true,
);

/// A free port on this machine.
Future<int> freePort() async {
  final s = await ServerSocket.bind('127.0.0.1', 0);
  final p = s.port;
  await s.close();
  return p;
}

/// The first bytes a socket receives, as text.
Future<String> firstBytes(Socket socket) async {
  final data = await socket.first.timeout(const Duration(seconds: 10));
  return utf8.decode(data, allowMalformed: true);
}

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('port forwarding', skip: skip, () {
    setUpAll(() {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
    });

    test('a rule stopped while it connects stays off', () async {
      final manager = ForwardManager();
      addTearDown(manager.dispose);
      final gate = Completer<void>();
      final client = await connect();
      final started = manager.start(
        ownRule(
          PortForwardEntry(id: 'f0', name: 'x', hostId: 'h', bindPort: await freePort(), destHost: 'h', destPort: 1),
          ({required attended}) => gate.future.then((_) => client),
        ),
      );
      await manager.stopAll();
      gate.complete();
      await started;
      expect(manager.running, 0);
      await client.done.catchError((_) {});
    });

    test('local: a port here reaches a port as seen from the server', () async {
      final local = await freePort();
      final rule = PortForwardEntry(
        id: 'f1',
        name: 'sshd on the server',
        hostId: 'h',
        bindPort: local,
        destHost: '127.0.0.1',
        destPort: 2222,
      );
      final active = await startForward(rule, await connect());
      addTearDown(active.stop);
      expect(active.boundPort, local);
      final socket = await Socket.connect('127.0.0.1', local);
      addTearDown(socket.destroy);
      expect(await firstBytes(socket), startsWith('SSH-2.0-'), reason: "the server's own sshd answered");
    });

    test('remote: a port on the server reaches a port here', () async {
      final service = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(service.close);
      service.listen((s) {
        s.write('pong-from-here\n');
        s.close();
      });
      const serverPort = 18022;
      final rule = PortForwardEntry(
        id: 'f2',
        name: 'back to me',
        hostId: 'h',
        kind: ForwardKind.remote,
        bindPort: serverPort,
        destHost: '127.0.0.1',
        destPort: service.port,
      );
      final active = await startForward(rule, await connect());
      addTearDown(active.stop);

      final probe = await connect();
      addTearDown(probe.close);
      final out = utf8.decode(await probe.run('nc -w 5 127.0.0.1 $serverPort </dev/null'));
      expect(out, contains('pong-from-here'));
    });

    test('dynamic: a SOCKS5 proxy here whose connections leave from the server', () async {
      final local = await freePort();
      final rule = PortForwardEntry(id: 'f3', name: 'socks', hostId: 'h', kind: ForwardKind.dynamic, bindPort: local);
      final active = await startForward(rule, await connect());
      addTearDown(active.stop);

      final socket = await Socket.connect('127.0.0.1', local);
      addTearDown(socket.destroy);
      final replies = StreamIterator(socket);
      Future<List<int>> read() async {
        expect(await replies.moveNext().timeout(const Duration(seconds: 10)), isTrue);
        return replies.current;
      }

      socket.add([5, 1, 0]); // SOCKS5, one method: no authentication
      expect(await read(), [5, 0]);
      // CONNECT 127.0.0.1:2222, as the server sees it.
      socket.add([5, 1, 0, 1, 127, 0, 0, 1, 2222 >> 8, 2222 & 0xff]);
      var reply = await read();
      expect(reply.take(2), [5, 0], reason: 'the proxy connected');
      // The reply may already carry the start of the banner.
      var text = utf8.decode(reply.skip(10).toList(), allowMalformed: true);
      while (!text.contains('SSH-2.0-')) {
        reply = await read();
        text += utf8.decode(reply, allowMalformed: true);
      }
      expect(text, contains('SSH-2.0-'));
    });

    for (final kind in [ForwardKind.local, ForwardKind.dynamic]) {
      Future<Socket> openThrough(ActiveForward active, int serverPort) async {
        final socket = await Socket.connect('127.0.0.1', active.boundPort);
        if (kind == ForwardKind.local) return socket;
        socket.add([5, 1, 0]);
        socket.add([5, 1, 0, 1, 127, 0, 0, 1, serverPort >> 8, serverPort & 0xff]);
        return socket;
      }

      final greeting = kind == ForwardKind.dynamic ? 12 : 0;

      test('${kind.name}: a slow reader gets the whole download', () async {
        const size = 48 * 1024 * 1024;
        final serverPort = 18110 + kind.index;
        final server = await connect();
        addTearDown(server.close);
        server.run('head -c $size /dev/zero | nc -lN 127.0.0.1 $serverPort').ignore();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final active = await startForward(
          PortForwardEntry(
            id: 'slow',
            name: 'slow',
            hostId: 'h',
            kind: kind,
            bindPort: 0,
            destHost: '127.0.0.1',
            destPort: serverPort,
          ),
          await connect(),
        );
        addTearDown(active.stop);
        final socket = await openThrough(active, serverPort);
        addTearDown(socket.destroy);
        var received = 0;
        final reader = StreamIterator(socket);
        while (await reader.moveNext().timeout(const Duration(seconds: 20))) {
          if (received == 0) await Future<void>.delayed(const Duration(seconds: 5));
          received += reader.current.length;
        }
        expect(received - greeting, size);
      });

      test('${kind.name}: a program that has sent everything still gets the answer', () async {
        final counter = await ServerSocket.bind('127.0.0.1', 0);
        addTearDown(counter.close);
        counter.listen((client) async {
          final received = await client.fold(0, (total, bytes) => total + bytes.length);
          client.write(received);
          await client.close();
        });
        final onTheServer = await startForward(
          PortForwardEntry(
            id: 'counter',
            name: 'counter',
            hostId: 'h',
            kind: ForwardKind.remote,
            bindPort: 0,
            destHost: '127.0.0.1',
            destPort: counter.port,
          ),
          await connect(),
        );
        addTearDown(onTheServer.stop);
        final active = await startForward(
          PortForwardEntry(
            id: 'half',
            name: 'half',
            hostId: 'h',
            kind: kind,
            bindPort: 0,
            destHost: '127.0.0.1',
            destPort: onTheServer.boundPort,
          ),
          await connect(),
        );
        addTearDown(active.stop);
        final socket = await openThrough(active, onTheServer.boundPort);
        addTearDown(socket.destroy);
        final received = <int>[];
        final ended = socket.listen(received.addAll).asFuture<void>();
        for (var i = 0; i < 100 && received.length < greeting; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        socket.add(List.filled(300000, 0x61));
        await socket.close();
        await ended.timeout(const Duration(seconds: 20));
        expect(utf8.decode(received.sublist(greeting)), '300000');
      });
    }

    test('a port that is taken is reported', () async {
      final taken = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(taken.close);
      final rule = PortForwardEntry(
        id: 'f4',
        name: 'taken',
        hostId: 'h',
        bindPort: taken.port,
        destHost: 'x',
        destPort: 1,
      );
      await expectLater(
        startForward(rule, await connect()),
        throwsA(isA<ForwardException>().having((e) => e.problem, 'problem', ForwardProblem.portInUse)),
      );
    });

    test('an address that is not here, and a port the server keeps, are told apart', () async {
      const elsewhere = PortForwardEntry(
        id: 'f5',
        name: 'elsewhere',
        hostId: 'h',
        bindHost: '192.0.2.1',
        bindPort: 18099,
        destHost: 'x',
        destPort: 1,
      );
      await expectLater(
        startForward(elsewhere, await connect()),
        throwsA(isA<ForwardException>().having((e) => e.problem, 'problem', ForwardProblem.addressNotHere)),
      );
      const taken = PortForwardEntry(
        id: 'f6',
        name: 'taken there',
        hostId: 'h',
        kind: ForwardKind.remote,
        bindPort: 2222,
        destHost: 'x',
        destPort: 1,
      );
      await expectLater(
        startForward(taken, await connect()),
        throwsA(isA<ForwardException>().having((e) => e.problem, 'problem', ForwardProblem.refusedByServer)),
      );
    });

    test('a rule stopped while its connections are open ends them, and starts again on the same port', () async {
      final target = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      addTearDown(target.close);
      target.listen((socket) => socket.write('here'));
      for (final kind in [ForwardKind.local, ForwardKind.remote]) {
        final rule = PortForwardEntry(
          id: kind.name,
          name: 'x',
          hostId: 'h',
          kind: kind,
          bindPort: await freePort(),
          destHost: '127.0.0.1',
          destPort: kind == ForwardKind.local ? 2222 : target.port,
        );
        for (var round = 0; round < 2; round++) {
          final active = await startForward(rule, await connect());
          final Stream<List<int>> stream;
          if (kind == ForwardKind.local) {
            stream = (await Socket.connect('127.0.0.1', rule.bindPort)).asBroadcastStream();
          } else {
            final through = await connect();
            addTearDown(through.close);
            stream = (await through.forwardLocal('127.0.0.1', rule.bindPort)).stream.asBroadcastStream();
          }
          final ended = stream.handleError((_) {}).drain<void>();
          await stream.first.timeout(const Duration(seconds: 10));
          await active.stop().timeout(const Duration(seconds: 3));
          await ended.timeout(const Duration(seconds: 5));
        }
      }
    });

    test('a rule that drops connects again on its own, and one that is stopped does not', () async {
      final manager = ForwardManager();
      addTearDown(manager.dispose);
      final asked = <bool>[];
      late SSHClient client;
      final rule = PortForwardEntry(
        id: 'f7',
        name: 'again',
        hostId: 'h',
        bindPort: await freePort(),
        destHost: '127.0.0.1',
        destPort: 2222,
      );
      await manager.start(
        ownRule(rule, ({required attended}) async {
          asked.add(attended);
          return client = await connect();
        }),
      );
      expect(manager.active(rule.id), isNotNull);

      client.close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(manager.active(rule.id), isNull);
      expect(manager.isOn(rule.id), isTrue);
      expect(manager.retryIn(rule.id), 2);
      expect(manager.causeOf(rule.id)!.problem, ConnectProblem.disconnected);
      await _until(() => manager.active(rule.id) != null);
      expect(asked, [true, false], reason: 'a reconnection asks the user nothing');
      expect(manager.problemOf(rule.id), isNull);
      final socket = await Socket.connect('127.0.0.1', rule.bindPort);
      addTearDown(socket.destroy);
      expect(await firstBytes(socket), startsWith('SSH-2.0-'));

      client.close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(manager.attemptOf(rule.id), 2, reason: 'a connection that ends soon counts as another attempt');
      await manager.stop(rule.id);
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      expect(asked, hasLength(2));
      expect(manager.isOn(rule.id), isFalse);
    });

    test('an edited rule moves to its new port', () async {
      final manager = ForwardManager();
      addTearDown(manager.dispose);
      final rule = PortForwardEntry(
        id: 'f8',
        name: 'moves',
        hostId: 'h',
        bindPort: await freePort(),
        destHost: '127.0.0.1',
        destPort: 2222,
      );
      await manager.start(ownRule(rule, ({required attended}) => connect()));
      final moved = PortForwardEntry.fromJson(rule.id, {...rule.dataJson(), 'bind_port': await freePort()});
      await manager.restart(moved.id, moved);
      expect(manager.active(rule.id)!.boundPort, moved.bindPort);
      await expectLater(Socket.connect('127.0.0.1', rule.bindPort), throwsA(isA<SocketException>()));
    });
  });
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
