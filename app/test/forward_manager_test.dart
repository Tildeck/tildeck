import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/reconnection.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/models.dart';

import 'own_vault_support.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';

class UnreachableConnector extends SshConnector {
  UnreachableConnector() : super(knownHosts: MemoryKnownHosts());

  @override
  Future<SSHClient> connect(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
    bool askUser = true,
  }) async => throw const ConnectException(ConnectProblem.unreachable);
}

class WaitingConnector extends SshConnector {
  WaitingConnector() : super(knownHosts: MemoryKnownHosts());

  final targets = <String>[];

  @override
  Future<SSHClient> connect(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
    bool askUser = true,
  }) {
    targets.add(target.host);
    return Completer<SSHClient>().future;
  }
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

class RefusingClient extends SignedInClient {
  RefusingClient({this.refuses = true});

  bool refuses;
  var requests = 0;

  @override
  Future<SSHPortForward> forwardRemotePort(
    String localHost,
    int localPort, {
    String bindHost = 'localhost',
    int? bindPort,
    SSHForwardErrorHandler? onConnectionError,
  }) async {
    requests++;
    return refuses ? throw SSHForwardError('refused') : OpenForward();
  }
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
    await manager.start(
      ownRule(rule, ({required attended}) async {
        if (failure case final problem?) throw ConnectException(problem);
        final client = SignedInClient();
        clients.add(client);
        return client;
      }),
    );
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

  test('rules on other hosts do not wait for one that does not answer, and those on the same host do', () async {
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    final office = Completer<SSHClient>();
    final asked = <String>[];
    PortForwardEntry on(String host, String id) =>
        PortForwardEntry(id: id, name: id, hostId: host, bindPort: 0, destHost: 'g', destPort: 3000);
    final starting = manager.startAll([
      for (final rule in [on('office', 'a'), on('office', 'b')])
        ownRule(rule, ({required attended}) {
          asked.add(rule.id);
          return office.future;
        }),
      ownRule(on('home', 'c'), ({required attended}) async => SignedInClient()),
    ]);
    await settled();
    expect(manager.active('c'), isNotNull);
    expect(asked, ['a']);
    office.completeError(const ConnectException(ConnectProblem.timeout));
    await starting;
    expect(asked, ['a', 'b']);
  });

  test('a rule whose connection drops again just after the sign-in goes on trying', () async {
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    final clients = [SignedInClient(), LostClient(), SignedInClient()];
    var used = 0;
    await manager.start(ownRule(rule, ({required attended}) async => clients[used++]));
    clients.first.close();
    await settled();
    Reconnection.tryAllNow();
    await settled();
    expect((used, manager.retryIn(rule.id) != null), (2, true));
    Reconnection.tryAllNow();
    await settled();
    expect(manager.active(rule.id), isNotNull);
  });

  group('a port on the server that is refused', () {
    const remote = PortForwardEntry(
      id: 'f2',
      name: 'Back',
      hostId: 'h1',
      kind: ForwardKind.remote,
      bindPort: 8022,
      destHost: 'localhost',
      destPort: 22,
    );
    late ForwardManager manager;
    late List<RefusingClient> clients;
    var used = 0;

    setUp(() {
      manager = ForwardManager();
      used = 0;
    });
    tearDown(() => manager.dispose());

    Future<void> droppedWith(List<RefusingClient> next) async {
      clients = [RefusingClient(refuses: false), ...next];
      await manager.start(ownRule(remote, ({required attended}) async => clients[used++]));
      expect(manager.active(remote.id), isNotNull);
      clients.first.close();
      await settled();
      Reconnection.tryAllNow();
      await settled();
    }

    Future<void> tryAgain() async {
      Reconnection.tryAllNow();
      await settled();
    }

    test('after a drop is asked for again on the same connection, without another sign-in', () async {
      await droppedWith([RefusingClient()]);
      for (var tries = 1; tries <= 5; tries++) {
        expect((clients.last.requests, used, clients.last.isClosed), (tries, 2, false));
        expect(manager.problemOf(remote.id), ForwardProblem.refusedByServer);
        expect(manager.retryIn(remote.id), isNotNull);
        await tryAgain();
      }
      clients.last.refuses = false;
      await tryAgain();
      expect((manager.active(remote.id) != null, manager.problemOf(remote.id), used), (true, null, 2));
    });

    test('is asked for on a new connection when that one drops meanwhile', () async {
      await droppedWith([RefusingClient(), RefusingClient(refuses: false)]);
      clients[1].close();
      await settled();
      expect((used, manager.retryIn(remote.id) != null), (2, true));
      await tryAgain();
      expect((used, manager.active(remote.id) != null), (3, true));
    });

    test('is left alone, and its connection closed, when the user stops the rule', () async {
      await droppedWith([RefusingClient()]);
      await manager.stop(remote.id);
      expect((clients.last.isClosed, manager.isOn(remote.id)), (true, false));
      await tryAgain();
      expect((clients.last.requests, used), (1, 2));
    });

    test('ends the rule when the user has just started it', () async {
      clients = [RefusingClient()];
      await manager.start(ownRule(remote, ({required attended}) async => clients[used++]));
      expect((manager.isOn(remote.id), clients.single.isClosed), (false, true));
      expect(manager.problemOf(remote.id), ForwardProblem.refusedByServer);
    });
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
    await shell.openFromMenu('forwards');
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

  group('a running rule edited beside the list restarts with what was saved when the user goes to another page', () {
    Future<(Shell, WaitingConnector)> editing(WidgetTester tester) async {
      final connector = WaitingConnector();
      final shell = await Shell.start(
        tester,
        hosts: [
          for (final id in ['h1', 'h2'])
            HostEntry(id: id, name: id, host: '$id.test', username: 'ops', password: testSecret()),
        ],
        rules: const [
          PortForwardEntry(id: 'f1', name: 'Grafana', hostId: 'h1', bindPort: 3000, destHost: 'g', destPort: 3000),
        ],
        connector: connector,
      );
      await shell.tap('nav-forwards');
      await shell.tap('forwardSwitch-Grafana');
      expect(connector.targets, ['h1.test']);
      await shell.tap('forwardMenu-Grafana');
      await shell.tap('editForward');
      return (shell, connector);
    }

    Future<void> typePort(Shell shell, String port) async {
      await shell.tester.enterText(shell.key('forwardBindPort'), port);
      await shell.tester.pump();
    }

    testWidgets('also when it is saved only at that moment', (tester) async {
      final (shell, connector) = await editing(tester);
      await typePort(shell, '3001');
      await shell.tap('nav-keys');
      expect(shell.vault.forwards.single.bindPort, 3001);
      expect(connector.targets, ['h1.test', 'h1.test']);
    });

    testWidgets('and only once for all that was saved while typing', (tester) async {
      final (shell, connector) = await editing(tester);
      for (final port in ['3001', '3002']) {
        await typePort(shell, port);
        await tester.pump(const Duration(seconds: 1));
        await shell.settle();
      }
      expect(shell.vault.forwards.single.bindPort, 3002);
      expect(connector.targets, ['h1.test'], reason: 'not at each pause in the typing');
      await shell.tap('nav-keys');
      expect(connector.targets, ['h1.test', 'h1.test']);
    });

    testWidgets('through another host when that was changed', (tester) async {
      final (shell, connector) = await editing(tester);
      await shell.tap('forwardHost');
      await tester.tap(find.text('h2').last);
      await shell.settle();
      await shell.tap('nav-keys');
      expect(connector.targets, ['h1.test', 'h2.test']);
    });

    testWidgets('and an edit finished only after coming back', (tester) async {
      final (shell, connector) = await editing(tester);
      await typePort(shell, '');
      await shell.tap('nav-keys');
      expect(connector.targets, ['h1.test'], reason: 'nothing was saved');
      await shell.tap('nav-forwards');
      await typePort(shell, '3001');
      await shell.tap('saveForward');
      expect(shell.vault.forwards.single.bindPort, 3001);
      expect(connector.targets, ['h1.test', 'h1.test']);
    });
  });
}
