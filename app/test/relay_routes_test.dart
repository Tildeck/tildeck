import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/history_recorder.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/proxy.dart';
import 'package:tildeck/ssh/reconnection.dart';
import 'package:tildeck/ssh/relay.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/known_hosts_page.dart';
import 'package:tildeck/ui/quick_connect.dart';
import 'package:tildeck/ui/server_picker.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_files.dart' show FakeServer, FakeServerBrowser;
import 'fake_relay.dart';
import 'hosts_support.dart';
import 'own_vault_support.dart';
import 'shell_harness.dart' show Shell;
import 'test_secrets.dart';
import 'waits.dart';

const office = RelayEntry(id: 'relay-office', name: 'Office', agentId: 'agent-office');
const home = RelayEntry(id: 'relay-home', name: 'Home', agentId: 'agent-home');
const ed25519 = 'ssh-ed25519';
const oneKey = KnownHost(type: ed25519, fingerprint: 'SHA256:one');
const otherKey = KnownHost(type: ed25519, fingerprint: 'SHA256:other');

Future<bool> refuse({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => false;

void main() {
  final t = lookupAppLocalizations(const Locale('en'));

  SyncAccount account({String server = 'https://sync.example.test'}) => SyncAccount(
    server: server,
    email: 'user@example.test',
    deviceId: 'device',
    deviceName: 'Laptop',
    token: testSecret(),
  );

  HostEntry machine(String id, {Map<String, Object?> also = const {}, String at = '10.0.0.5'}) =>
      HostEntry.fromJson(id, {'name': id, 'host': at, 'username': 'ops', 'password': testSecret(), ...also});

  RelayRoute through(RelayEntry relay) => RelayRoute(agentId: relay.agentId, name: relay.name, account: account());

  ConnectionTarget target({RelayRoute? relay, ConnectionTarget? jump, String host = '10.0.0.5'}) =>
      ConnectionTarget(host: host, username: 'ops', relay: relay, jump: jump);

  group('the choice', () {
    test('a host uses its own agent, or its group\'s, or refuses both a proxy and an agent', () async {
      final vault = await newVault([
        office,
        const GroupEntry(id: 'g', name: 'Site', proxyId: 'relay-office'),
        const ProxyEntry(id: 'proxy', name: 'Proxy', kind: ProxyKind.http, host: 'proxy.test', port: 3128),
      ]);
      ProxyChoice of(Map<String, Object?> also) => ProxyChoice.of(vault, machine('h', also: also));
      expect(of({'proxy_id': 'relay-office'}).relay?.agentId, 'agent-office');
      expect(of({'group': 'Site'}).relay?.agentId, 'agent-office');
      expect(of({'group': 'Site', 'proxy_id': 'proxy'}).relay, isNull);
      expect(of({'group': 'Site', 'no_proxy': true}).isNone, isTrue);
      expect(of({'proxy_id': 'relay-gone'}).broken, isTrue);
      expect(isReachedDirectly(vault, machine('h', also: {'group': 'Site'})), isFalse);
      expect(isReachedDirectly(vault, machine('h', also: {'proxy_id': 'relay-gone'})), isFalse);
      expect(isReachedDirectly(vault, machine('h', also: {'jump_host_id': 'gone'})), isFalse);
      expect(isReachedThrough(vault, machine('h'), null), isTrue);
      expect(isReachedThrough(vault, machine('h', also: {'group': 'Site'}), 'agent-office'), isTrue);
      expect(isReachedThrough(vault, machine('h', also: {'group': 'Site'}), null), isFalse);
      expect(isReachedThrough(vault, machine('h', also: {'proxy_id': 'relay-gone'}), null), isFalse);
      expect(isReachedThrough(vault, machine('h', also: {'jump_host_id': 'gone'}), null), isFalse);
      expect(SessionSettings.of(vault, machine('h', also: {'group': 'Site'})).mosh, isFalse);
    });

    test('a version that does not know agents keeps the entry, and stops instead of connecting directly', () async {
      final asSeenByAnOlderVersion = UnknownEntry(id: 'relay-office', type: 'relay', data: office.dataJson().cast());
      final vault = await newVault([asSeenByAnOlderVersion]);
      final host = machine('h', also: {'proxy_id': 'relay-office'});
      expect(ProxyChoice.of(vault, host).broken, isTrue);
      expect(host.proxyId, 'relay-office');
      expect(asSeenByAnOlderVersion.dataJson(), {'name': 'Office', 'agent_id': 'agent-office'});
      expect(VaultEntry.fromJson('relay-office', 'relay', office.dataJson().cast()), isA<RelayEntry>());
    });
  });

  group('the target', () {
    Future<BuildContext> pump(WidgetTester tester) async {
      await tester.pumpWidget(localized(const Scaffold()));
      return tester.element(find.byType(Scaffold));
    }

    testWidgets('goes through the agent only for the first hop', (tester) async {
      final vault = await tester.vaultWith([
        office,
        machine('jump', also: {'proxy_id': 'relay-office'}),
        machine('inside', at: '10.0.0.9', also: {'jump_host_id': 'jump', 'proxy_id': 'relay-office'}),
      ]);
      await tester.runAsync(() => vault.setAccount(account()));
      final context = await pump(tester);
      final inside = (await connectionTargetFor(context, vault, vault.entry<HostEntry>('inside')!))!;
      expect(inside.relay, isNull);
      expect(inside.jump?.relay?.agentId, 'agent-office');
      expect(inside.knownAs, '10.0.0.9/agent-office', reason: 'the same address at another site is another machine');
      expect(
        inside.addresses,
        containsAll([ownAddress('10.0.0.9', 22), ownAddress('10.0.0.9/agent-office', 22), ownAddress('10.0.0.5', 22)]),
      );
    });

    testWidgets('without an account, and for Telnet, the app explains and does not connect', (tester) async {
      final vault = await tester.vaultWith([
        office,
        machine('ssh', also: {'proxy_id': 'relay-office'}),
        machine('telnet', also: {'proxy_id': 'relay-office', 'protocol': 'telnet'}),
        machine('jump', also: {'proxy_id': 'relay-office'}),
        machine('behind', also: {'jump_host_id': 'jump', 'protocol': 'telnet'}),
      ]);
      Future<ConnectionTarget?> open(String id, {String? says}) async {
        final context = await pump(tester);
        final opening = connectionTargetFor(context, vault, vault.entry<HostEntry>(id)!);
        await tester.pumpAndSettle();
        if (says != null) {
          expect(find.text(says), findsOneWidget);
          expect(tester.getSize(find.text(says)).width, lessThanOrEqualTo(420), reason: 'a line that is easy to read');
          await tester.tap(find.text(t.close));
          await tester.pumpAndSettle();
        }
        return opening;
      }

      expect(await open('ssh', says: t.missingRelayAccount('ssh')), isNull);
      await tester.runAsync(() => vault.setAccount(account()));
      expect((await open('ssh'))?.relay?.agentId, 'agent-office');
      expect(await open('telnet', says: t.telnetThroughRelay('telnet')), isNull);
      expect((await open('behind'))?.jump?.relay?.agentId, 'agent-office');
    });
  });

  test('two agents with the same address lead to two servers', () {
    final atOffice = target(relay: through(office)), atHome = target(relay: through(home));
    expect(atOffice.reachesSameAddress(atHome), isFalse);
    expect(atOffice.reachesSameAddress(target()), isFalse);
    expect(atOffice.reachesSameAddress(target(relay: through(office))), isTrue, reason: 'the token does not count');
    expect(atOffice.withStartupCommand('w').relay, same(atOffice.relay));
  });

  group('host keys', () {
    test('are known for each agent, and fall back to the key of the plain address', () async {
      final keys = MemoryKnownHosts();
      final atOffice = target(relay: through(office)), atHome = target(relay: through(home));
      await keys.trustOwn('10.0.0.5', 22, oneKey);
      expect((await keys.checkFor(atHome, otherKey)).status, HostKeyStatus.changed);
      await keys.trustOwn(atHome.knownAs, 22, otherKey);
      expect((await keys.checkFor(atHome, otherKey)).status, HostKeyStatus.trusted);
      expect((await keys.checkFor(atOffice, oneKey)).status, HostKeyStatus.trusted);
      expect((await keys.checkFor(target(), oneKey)).status, HostKeyStatus.trusted);
      expect(
        (await keys.checkFor(target(host: '10.0.0.6', relay: through(home)), oneKey)).status,
        HostKeyStatus.unknown,
      );
    });

    test('a key found under the plain address stays trusted at the agent after that address got another', () async {
      final vault = await newVault(const []);
      final keys = VaultKnownHosts(vault);
      final atOffice = target(relay: through(office));
      await keys.trustOwn('10.0.0.5', 22, oneKey);
      expect((await keys.checkFor(atOffice, oneKey)).status, HostKeyStatus.trusted);
      await keys.trustOwn('10.0.0.5', 22, otherKey);
      expect((await keys.checkFor(atOffice, oneKey)).status, HostKeyStatus.trusted);
      expect((await keys.checkFor(target(), oneKey)).status, HostKeyStatus.changed);
      expect(
        {for (final e in vault.knownHosts) (e.address, e.agentId)},
        {('10.0.0.5', null), ('10.0.0.5', 'agent-office')},
      );
    });

    test('while the vault is locked both names answer, and nothing is written', () async {
      final password = testSecret();
      final vault = await newVault(const [], password: password);
      final keys = VaultKnownHosts(vault);
      final atOffice = target(relay: through(office));
      await keys.trustOwn('10.0.0.5', 22, oneKey);
      keys.hold('session', atOffice.addresses);
      vault.lock();
      expect((await keys.checkFor(atOffice, oneKey)).status, HostKeyStatus.trusted);
      expect((await keys.checkFor(atOffice, otherKey)).status, HostKeyStatus.changed);
      await vault.unlock(password);
      expect(vault.knownHosts, hasLength(1));
    });

    testWidgets('the page tells the agents apart, and adds the server with its agent', (tester) async {
      tester.window(phoneScreen);
      final vault = await tester.vaultWith([
        office,
        for (final (id, name) in [
          ('plain', '10.0.0.5'),
          ('office', KnownHostEntry.nameAt('10.0.0.5', 'agent-office')),
          ('gone', KnownHostEntry.nameAt('10.0.0.5', 'agent-gone')),
        ])
          KnownHostEntry(id: id, host: name, port: 22, keyType: ed25519, fingerprint: 'SHA256:$id'),
      ]);
      await tester.pumpWidget(localized(KnownHostsPage(vault: vault)));
      await tester.pumpAndSettle();
      expect(find.text('10.0.0.5'), findsNWidgets(3));
      expect(find.text(t.knownThroughRelay('Office')), findsOneWidget);
      expect(find.text(t.knownThroughRemovedRelay), findsOneWidget);
      expect(byKey('addAsHost-10.0.0.5/agent-gone'), findsNothing, reason: 'it would be reached directly');
      await tester.tapKey('addAsHost-10.0.0.5/agent-office');
      await tester.type('username', 'ops');
      await tester.tapKey('saveHost');
      expect((vault.hosts.single.host, vault.hosts.single.proxyId), ('10.0.0.5', 'relay-office'));
      expect(byKey('addAsHost-10.0.0.5/agent-office'), findsNothing);
      expect(byKey('addAsHost-10.0.0.5'), findsOneWidget, reason: 'the saved host is another machine');
    });

    testWidgets('the page knows a saved host that is reached inside the connection of a jump host', (tester) async {
      tester.window(phoneScreen);
      final vault = await tester.vaultWith([
        office,
        machine('jump', also: {'proxy_id': 'relay-office'}),
        machine('inside', at: '10.0.0.9', also: {'jump_host_id': 'jump'}),
        KnownHostEntry(
          id: 'k',
          host: KnownHostEntry.nameAt('10.0.0.9', 'agent-office'),
          port: 22,
          keyType: ed25519,
          fingerprint: 'SHA256:k',
        ),
      ]);
      await tester.pumpWidget(localized(KnownHostsPage(vault: vault)));
      await tester.pumpAndSettle();
      expect(byKey('knownHost-10.0.0.9/agent-office'), findsOneWidget);
      expect(byKey('addAsHost-10.0.0.9/agent-office'), findsNothing);
    });
  });

  group('the history', () {
    test('keeps the agent of a terminal, and does not open it again as a direct connection', () async {
      final vault = await newVault([machine('direct')]);
      final session = TerminalSession(
        target(
          host: '10.0.0.9',
          jump: target(relay: through(office)),
        ),
      );
      addTearDown(session.dispose);
      recordHistory(vault, session);
      for (final state in [SessionState.connected, SessionState.closed]) {
        session
          ..state = state
          ..notifyListeners();
      }
      await vault.flush();
      final entry = vault.history.single;
      expect((entry.agentId, entry.endedAt != null), ('agent-office', true));

      ConnectionLogEntry read(Map<String, Object?> also) => ConnectionLogEntry.fromJson('l', {
        'label': 'ops@10.0.0.5',
        'started_at': '2026-12-25T09:00:00Z',
        'protocol': 'ssh',
        ...also,
      });
      final throughOffice = read({'agent_id': 'agent-office', 'host_id': 'deleted'});
      expect(ConnectionLogEntry.fromJson('l', throughOffice.dataJson().cast()).agentId, 'agent-office');
      expect(placeOfConnection(vault, throughOffice), isNull);
      expect(placeOfConnection(vault, read({'agent_id': 'agent-office', 'host_id': 'direct'}))?.host.id, 'direct');
      final old = read(const {});
      expect(old.dataJson().containsKey('agent_id'), isFalse);
      expect(placeOfConnection(vault, old)?.host.id, 'direct');
    });

    test('keeps the agent of files', () async {
      final vault = await newVault(const []);
      final browser = FakeServerBrowser(FakeServer());
      final closed = recordFilesHistory(vault, browser, server: () => (label: 'ops@10.0.0.5', agentId: 'agent-office'));
      await browser.start();
      closed();
      await vault.flush();
      expect((vault.history.single.agentId, vault.history.single.files), ('agent-office', true));
    });

    test('names the agent of the first hop', () async {
      final vault = await newVault([
        office,
        home,
        machine('jump', also: {'proxy_id': 'relay-office'}),
        machine('inside', also: {'jump_host_id': 'jump', 'proxy_id': 'relay-home'}),
        machine('plain'),
      ]);
      expect(
        [
          for (final id in ['jump', 'inside', 'plain']) agentOf(vault, vault.entry<HostEntry>(id)!)?.agentId,
        ],
        ['agent-office', 'agent-office', null],
      );
      final places = ServerPlaces(vault: vault, browse: (_) => throw UnimplementedError());
      expect(
        [
          for (final id in ['inside', 'plain']) places.titleOf(vault.at(vault.entry<HostEntry>(id)!)),
        ],
        ['ops@10.0.0.5 · Office', 'ops@10.0.0.5'],
      );
    });
  });

  Future<void> openFilesOfFirstHost(Shell shell) async {
    final tester = shell.tester;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await shell.settle();
    await shell.tap('paletteItem-0');
  }

  Future<void> moveBehindTheAgent(PersonalVault vault, HostEntry host) async {
    await vault.setAccount(account(server: 'http://127.0.0.1:1'));
    await vault.put(HostEntry.fromJson(host.id, {...host.dataJson(), 'proxy_id': office.id}));
  }

  testWidgets('the terminal of files that never opened reaches the host as it is saved now', (tester) async {
    useRealSockets();
    final closed = (await tester.runAsync(() => ServerSocket.bind(InternetAddress.loopbackIPv4, 0)))!;
    final host = machine('machine', at: '127.0.0.1', also: {'port': closed.port});
    await tester.runAsync(closed.close);
    final shell = await Shell.start(
      tester,
      connector: SshConnector(knownHosts: MemoryKnownHosts()),
      entries: const [office],
      hosts: [host],
    );
    await openFilesOfFirstHost(shell);
    await shell.until(() => shell.shows('filesRetry'), 'the server that does not answer');
    await tester.untilDone(() => moveBehindTheAgent(shell.vault, host), 'the host behind the agent');
    await tester.tap(shell.key('tab-0'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('tabTerminal');
    await shell.until(() => find.byType(TerminalPanel).evaluate().isNotEmpty, 'the terminal');
    final opened = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.target;
    expect((opened.host, opened.site?.agentId), ('127.0.0.1', office.agentId));
    await tester.pumpWidget(const SizedBox());
    await shell.settle();
  });

  testWidgets('files that are still connecting keep the name of the server they connect to', (tester) async {
    useRealSockets();
    final silent = (await tester.runAsync(() => ServerSocket.bind(InternetAddress.loopbackIPv4, 0)))!;
    final sockets = <Socket>[];
    silent.listen((socket) {
      sockets.add(socket);
      socket.listen((_) {}, onError: (_) {});
    });
    final host = machine('machine', at: '127.0.0.1', also: {'port': silent.port});
    final shell = await Shell.start(
      tester,
      connector: SshConnector(knownHosts: MemoryKnownHosts()),
      entries: const [office],
      hosts: [host],
    );
    await openFilesOfFirstHost(shell);
    await shell.until(() => sockets.isNotEmpty, 'the connection');
    final files = tester.widget<FilesPage>(find.byType(FilesPage)).browser;
    final name = files.serverTitle;
    await tester.untilDone(() async {
      await moveBehindTheAgent(shell.vault, host);
      expect((await files.terminalTarget!())?.site?.agentId, office.agentId);
    }, 'the terminal of the moved host');
    expect((name, files.serverTitle), ('ops@127.0.0.1:${silent.port}', name));
    await tester.runAsync(() async {
      await silent.close();
      for (final socket in sockets) {
        socket.destroy();
      }
    });
    await shell.until(() => shell.shows('filesRetry'), 'the end of the connection');
    await tester.pumpWidget(const SizedBox());
    await shell.settle();
  });

  test('two sites with one address are two servers to copy files with', () {
    final sessions = [
      for (final (relay, state) in [
        (through(office), SessionState.connected),
        (through(home), SessionState.connected),
        (null, SessionState.connected),
        (null, SessionState.connected),
        (through(const RelayEntry(id: 'r', name: 'Lab', agentId: 'agent-lab')), SessionState.closed),
      ])
        TerminalSession(target(relay: relay))..state = state,
    ];
    for (final session in sessions) {
      addTearDown(session.dispose);
    }
    final asked = <TerminalSession>[];
    final servers = openServersOf(sessions, (session) {
      asked.add(session);
      return FakeServerBrowser(FakeServer());
    });
    expect(
      [for (final server in servers) server.label],
      ['ops@10.0.0.5 · Office', 'ops@10.0.0.5 · Home', 'ops@10.0.0.5'],
    );
    servers[1].files();
    expect(asked.single, same(sessions[1]));
  });

  test('the token of the last sign-in is the one used while the vault is locked', () async {
    useRealSockets();
    final relay = await FakeRelay.start();
    addTearDown(relay.close);
    final machine = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(machine.close);
    machine.listen((socket) => socket.listen((_) {}, onError: (_) {}));
    final password = testSecret();
    final vault = await newVault(const [office], password: password);
    final first = relay.account(), second = relay.account();
    await vault.setAccount(first);
    final opened = target(relay: RelayRoute.of(vault, office));
    final copy = opened.withStartupCommand('w');

    Future<void> connect(SyncAccount as) async {
      final socket = await connectThroughRelay(copy.relay!, '127.0.0.1', machine.port);
      await socket.close();
      expect(relay.tokens.last == as.token, isTrue);
    }

    await connect(first);
    vault.lock();
    await connect(first);
    await vault.unlock(password);
    await vault.setAccount(second);
    relay.unknownTokens.add(first.token);
    await connect(second);
    vault.lock();
    await connect(second);
    await vault.unlock(password);
    await vault.setAccount(null);
    await expectLater(
      connectThroughRelay(opened.relay!, '127.0.0.1', machine.port),
      throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', ConnectProblem.relayRefused)),
    );
  });

  test('a rule goes on trying while the server or the agent is away, and stops when it is refused', () async {
    useRealSockets();
    final relay = await FakeRelay.start();
    addTearDown(relay.close);
    final connector = SshConnector(knownHosts: MemoryKnownHosts());
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    const rule = PortForwardEntry(id: 'f', name: 'Grafana', hostId: 'h', bindPort: 0, destHost: 'g', destPort: 3000);
    final route = relay.route();
    Future<void> run() => manager.startAll([
      ownRule(
        rule,
        ({required attended}) => connector.connect(target(relay: route), promptHostKey: refuse, askUser: false),
      ),
    ], keepTrying: true);

    for (final (prepare, expected) in <(void Function(), ConnectProblem)>[
      (() => relay.httpStatuses.add(502), ConnectProblem.unreachable),
      (() => relay.httpStatuses.add(404), ConnectProblem.relayUnsupported),
      (() => relay.refusals.add('relay_agent_offline'), ConnectProblem.relayOffline),
      (() => relay.refusals.add('relay_address_unreachable'), ConnectProblem.unreachable),
      (() => relay.refusals.add('relay_too_many_connections'), ConnectProblem.relayFull),
      (() => relay.refusals.add('rate_limited'), ConnectProblem.relayRateLimited),
      (() => relay.refusals.add('database_unavailable'), ConnectProblem.relayServerFailing),
    ]) {
      prepare();
      await run();
      expect(manager.causeOf(rule.id)?.problem, expected);
      expect(manager.retryIn(rule.id), isNotNull, reason: expected.name);
      await manager.stop(rule.id);
    }
    for (final code in ['unauthorized', 'relay_agent_not_found', 'relay_address_not_allowed', 'relay_disabled']) {
      relay.refusals.add(code);
      await run();
      expect(manager.retryIn(rule.id), isNull, reason: code);
      expect(manager.isOn(rule.id), isFalse, reason: code);
    }
    await relay.close();
    await run();
    expect(manager.causeOf(rule.id)?.via, '127.0.0.1');
    expect(manager.retryIn(rule.id), isNotNull);
  });

  test('a connection that worked comes back after two answers of a server that is restarting', () {
    var tries = 0;
    final reconnection = Reconnection(allowed: () => true, again: () => tries++, changed: () {});
    addTearDown(reconnection.stop);
    reconnection.connected();
    reconnection.lost(ConnectProblem.disconnected);
    for (var i = 0; i < 2; i++) {
      Reconnection.tryAllNow();
      reconnection.lost(ConnectProblem.relayUnsupported);
      expect(reconnection.waiting, isNotNull);
    }
    Reconnection.tryAllNow();
    expect(tries, 3);
  });
}
