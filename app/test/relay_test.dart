import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/relay.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_relay.dart';

Matcher problem(ConnectProblem problem, String? via) =>
    throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', problem).having((e) => e.via, 'via', via));

void main() {
  late FakeRelay relay;
  late ServerSocket echo;

  setUp(() async {
    relay = await FakeRelay.start();
    echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    echo.listen((socket) => socket.addStream(socket).ignore());
  });

  tearDown(() async {
    await relay.close();
    await echo.close();
  });

  Future<RelaySocket> open([RelayRoute? route]) => connectThroughRelay(route ?? relay.route(), '127.0.0.1', echo.port);

  Future<List<int>> read(RelaySocket socket, int length) async {
    final bytes = BytesBuilder();
    await for (final piece in socket.stream) {
      bytes.add(piece);
      if (bytes.length >= length) break;
    }
    return bytes.takeBytes();
  }

  test('bytes pass both ways, also more than one message holds', () async {
    final account = relay.account();
    final socket = await open(relay.route(agentId: 'agent-7', account: account));
    final sent = Uint8List.fromList([for (var i = 0; i < 300000; i++) i * 7 % 251]);
    socket.sink.add(sent);
    expect(await read(socket, sent.length), sent);
    expect(relay.agents, ['agent-7']);
    expect(relay.targets, ['127.0.0.1:${echo.port}']);
    expect(relay.paths, ['/api/relay/connect']);
    expect(relay.tokens.single == account.token, isTrue, reason: 'the device token goes in the header');
    await socket.close();
  });

  test('bytes that arrive together with the answer are not lost', () async {
    relay.greeting = utf8.encode('SSH-2.0-early\r\n');
    final socket = await open();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(utf8.decode(await read(socket, relay.greeting.length)), 'SSH-2.0-early\r\n');
    socket.destroy();
  });

  test('a paused reader gets everything after it resumes', () async {
    final socket = await open();
    final received = BytesBuilder();
    final subscription = socket.stream.listen(received.add)..pause();
    final sent = Uint8List(200000);
    socket.sink.add(sent);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(received.length, 0);
    subscription.resume();
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (received.length < sent.length && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(received.length, sent.length);
    await subscription.cancel();
    await socket.close();
    await socket.done;
  });

  for (final MapEntry(key: code, value: (expected, at)) in {
    'relay_agent_offline': (ConnectProblem.relayOffline, 'agent'),
    'relay_agent_not_found': (ConnectProblem.relayMissing, 'agent'),
    'relay_address_not_allowed': (ConnectProblem.relayNotAllowed, 'agent'),
    'invalid_request': (ConnectProblem.relayNotAllowed, 'agent'),
    'relay_address_unreachable': (ConnectProblem.unreachable, null),
    'relay_disabled': (ConnectProblem.relayTurnedOff, 'server'),
    'relay_too_many_connections': (ConnectProblem.relayFull, 'server'),
    'rate_limited': (ConnectProblem.relayRateLimited, 'server'),
    'database_unavailable': (ConnectProblem.relayServerFailing, 'server'),
    'unauthorized': (ConnectProblem.relayRefused, 'server'),
    'token_expired': (ConnectProblem.relayRefused, 'server'),
    'account_disabled': (ConnectProblem.relayRefused, 'server'),
    'account_deletion_scheduled': (ConnectProblem.relayRefused, 'server'),
    'email_not_verified': (ConnectProblem.relayRefused, 'server'),
    'totp_setup_required': (ConnectProblem.relayRefused, 'server'),
    'unsupported_protocol': (ConnectProblem.relayRefused, 'server'),
    'a_code_from_the_future': (ConnectProblem.disconnected, 'server'),
  }.entries) {
    test('$code is told as ${expected.name}', () async {
      relay.refusals.add(code);
      final via = switch (at) {
        'agent' => 'Office',
        'server' => '127.0.0.1',
        _ => null,
      };
      await expectLater(open(), problem(expected, via));
    });
  }

  for (final (status, expected) in [
    (403, ConnectProblem.relayUnsupported),
    (404, ConnectProblem.relayUnsupported),
    (502, ConnectProblem.unreachable),
    (503, ConnectProblem.unreachable),
  ]) {
    test('a handshake answered with $status is told as ${expected.name}, at the sync server', () async {
      relay.httpStatuses.add(status);
      await expectLater(open(), problem(expected, '127.0.0.1'));
    });
  }

  test('a sync server that is down is what cannot be reached, not the machine', () async {
    final route = relay.route();
    await relay.close();
    await expectLater(open(route), problem(ConnectProblem.unreachable, '127.0.0.1'));
  });

  test('a certificate that is not trusted stops before the token is sent', () async {
    final plain = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(plain.close);
    plain.listen((socket) {
      socket.done.ignore();
      socket.listen((_) => socket.add(utf8.encode('this is not TLS')), onError: (_) {});
    });
    final account = relay.account();
    final secure = SyncAccount(
      server: 'https://127.0.0.1:${plain.port}',
      email: account.email,
      deviceId: account.deviceId,
      deviceName: account.deviceName,
      token: account.token,
    );
    await expectLater(open(relay.route(account: secure)), problem(ConnectProblem.unreachable, '127.0.0.1'));
  });

  test('a sync server that closes before it answers is told as not reachable', () async {
    final restarting = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(restarting.close);
    restarting.listen((socket) => socket.destroy());
    final account = relay.account();
    final route = relay.route(
      account: SyncAccount(
        server: 'http://127.0.0.1:${restarting.port}',
        email: account.email,
        deviceId: account.deviceId,
        deviceName: account.deviceName,
        token: account.token,
      ),
    );
    await expectLater(open(route), problem(ConnectProblem.unreachable, '127.0.0.1'));
  });

  test('a sync server that never answers ends in a timeout, at either step', () async {
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(silent.close);
    silent.listen((socket) => socket.listen((_) {}, onError: (_) {}));
    final account = relay.account();
    final route = relay.route(
      account: SyncAccount(
        server: 'http://127.0.0.1:${silent.port}',
        email: account.email,
        deviceId: account.deviceId,
        deviceName: account.deviceName,
        token: account.token,
      ),
    );
    const short = Duration(milliseconds: 200);
    await expectLater(
      connectThroughRelay(route, 'nas', 22, timeout: short),
      problem(ConnectProblem.timeout, '127.0.0.1'),
    );
    relay.answers = false;
    await expectLater(
      connectThroughRelay(relay.route(), 'nas', 22, answerTimeout: short),
      problem(ConnectProblem.timeout, '127.0.0.1'),
    );
  });

  test('the server says why it ends an open connection', () async {
    final socket = await open();
    final ended = socket.stream.drain<void>();
    expect(socket.refusal, isNull);
    await relay.endAll('unauthorized');
    await ended;
    expect(socket.refusal?.problem, ConnectProblem.relayRefused);
    expect(socket.refusal?.via, '127.0.0.1');
  });

  test('a connection that just ends has no reason', () async {
    final socket = await open();
    final ended = socket.stream.drain<void>();
    await relay.endAll();
    await ended;
    expect(socket.refusal, isNull);
    socket.sink.add([1, 2, 3]);
    socket.destroy();
  });
}
