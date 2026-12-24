import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/reconnection.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/models.dart';

import 'shell_harness.dart';
import 'test_secrets.dart';

class UnreachableConnector extends SshConnector {
  UnreachableConnector() : super(knownHosts: MemoryKnownHosts());

  @override
  Future<SSHClient> connect(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
    bool askUser = true,
  }) async => throw const ConnectException(ConnectProblem.unreachable);
}

class SignedInClient extends SSHClient {
  SignedInClient() : super(FakeConnection(), username: 'ops', keepAliveInterval: null);

  @override
  Future<SSHPortForward> forwardLocalPort(
    String remoteHost,
    int remotePort, {
    String bindHost = '127.0.0.1',
    int? bindPort,
    SSHForwardErrorHandler? onConnectionError,
  }) async => OpenForward();
}

class LostClient extends SignedInClient {
  @override
  Future<SSHPortForward> forwardLocalPort(
    String remoteHost,
    int remotePort, {
    String bindHost = '127.0.0.1',
    int? bindPort,
    SSHForwardErrorHandler? onConnectionError,
  }) async {
    close();
    throw SSHStateError('closed');
  }
}

class OpenForward implements SSHPortForward {
  final _closed = Completer<void>();

  @override
  String get host => '127.0.0.1';
  @override
  int get port => 3000;
  @override
  bool get isClosed => _closed.isCompleted;
  @override
  Future<void> get done => _closed.future;
  @override
  Future<void> close() async {
    if (!isClosed) _closed.complete();
  }
}

void main() {
  const rule = PortForwardEntry(id: 'f1', name: 'Grafana', hostId: 'h1', bindPort: 0, destHost: 'g', destPort: 3000);

  Future<void> settled() => Future<void>.delayed(const Duration(milliseconds: 50));

  test('a rule that dropped goes on trying until it is back, and a refused sign-in ends it with its reason', () async {
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    ConnectProblem? failure;
    final clients = <SSHClient>[];
    await manager.start(rule, ({required attended}) async {
      if (failure case final problem?) throw ConnectException(problem);
      final client = SignedInClient();
      clients.add(client);
      return client;
    });
    expect(manager.active(rule.id), isNotNull);

    failure = ConnectProblem.unreachable;
    clients.last.close();
    await settled();
    for (var i = 0; i < 20; i++) {
      expect(manager.retryIn(rule.id), isNotNull);
      Reconnection.tryAllNow();
      await settled();
    }
    failure = null;
    Reconnection.tryAllNow();
    await settled();
    expect((manager.active(rule.id) != null, manager.problemOf(rule.id)), (true, null));

    failure = ConnectProblem.authFailed;
    clients.last.close();
    await settled();
    Reconnection.tryAllNow();
    await settled();
    expect((manager.isOn(rule.id), manager.retryIn(rule.id)), (false, null));
    expect(manager.causeOf(rule.id)?.problem, ConnectProblem.authFailed);
    await manager.stop(rule.id);
    expect(manager.problemOf(rule.id), isNull);
  });

  test('a rule whose connection drops again just after the sign-in goes on trying', () async {
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    final clients = [SignedInClient(), LostClient(), SignedInClient()];
    var used = 0;
    await manager.start(rule, ({required attended}) async => clients[used++]);
    clients.first.close();
    await settled();
    Reconnection.tryAllNow();
    await settled();
    expect((used, manager.retryIn(rule.id) != null), (2, true));
    Reconnection.tryAllNow();
    await settled();
    expect(manager.active(rule.id), isNotNull);
  });

  testWidgets('on a phone a rule that failed stays in Connections with its reason, to try again or put away', (
    tester,
  ) async {
    final shell = await Shell.start(
      tester,
      size: const Size(360, 740),
      hosts: [HostEntry(id: 'h1', name: 'Web', host: 'web.test', username: 'ops', password: testSecret())],
      rules: [rule],
      connector: UnreachableConnector(),
    );
    await shell.tap('openForwards');
    await shell.tap('forwardSwitch-Grafana');
    await shell.settle();
    await shell.back();
    await shell.tap('placeConnections');
    expect(find.textContaining('Could not reach the server.'), findsOneWidget);
    await shell.tap('retryForward-Grafana');
    expect(find.textContaining('Could not reach the server.'), findsOneWidget);
    await shell.tap('stopForward-Grafana');
    expect(find.text('Grafana'), findsNothing);
  });
}
