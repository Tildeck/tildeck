import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/sync/relay_agents.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/ui/account_page.dart' show momentText;
import 'package:tildeck/ui/proxy_editor.dart';
import 'package:tildeck/ui/relay_agents_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';

import 'account_support.dart';
import 'hosts_support.dart' show localized, phoneScreen, HostsTester;
import 'waits.dart';

Finder keyed(String key) => find.byKey(ValueKey(key));

void main() {
  useFakeServerForEachTest();

  final t = lookupAppLocalizations(const Locale('en'));

  Map<String, Object?> agent(String id, String name, {bool online = false, String? lastSeen}) => {
    'id': id,
    'name': name,
    'created_at': '2026-12-24T09:00:00Z',
    'last_seen_at': lastSeen,
    'online': online,
  };

  Future<PersonalVault> signedInVault(WidgetTester tester, [List<VaultEntry> entries = const []]) async {
    server.relaysAvailable = true;
    final vault = (await tester.runAsync(() async {
      final vault = (await registered()).$1.handOver();
      await vault.putAll(entries);
      return vault;
    }))!;
    RelayAgents.of(vault).serverFor = (address) => SyncServer(address, client: server.client);
    return vault;
  }

  Future<void> openPage(WidgetTester tester, PersonalVault vault) async {
    tester.window(phoneScreen);
    await tester.pumpWidget(localized(RelayAgentsPage(vault: vault)));
    await tester.until(() => find.byType(CircularProgressIndicator).evaluate().isEmpty, 'the list');
    await tester.pumpAndSettle();
    addTearDown(() => tester.pumpWidget(const SizedBox()));
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(keyed(key));
    await tester.pumpAndSettle();
  }

  testWidgets('an agent is added from the account page, and its token is shown once', (tester) async {
    tester.window(const Size(560, 2600));
    final vault = await signedInVault(tester);
    await tester.pumpWidget(
      TildeckApp(
        vault: vault,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(client: server.client),
        syncClient: server.client,
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        showKeyBar: false,
        initialLocale: const Locale('en'),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('tildeck/window'), (call) async {
      if (call.method == 'copySecret') copied = call.arguments as String;
      return null;
    });
    for (final key in ['openSync', 'openRelayAgents']) {
      await tester.until(() => keyed(key).evaluate().isNotEmpty, key);
      await tester.ensureVisible(keyed(key));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(keyed(key));
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.until(() => find.text(t.relayNone).evaluate().isNotEmpty, 'the empty list');
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(keyed('addRelay'));
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(keyed('newName'), 'Office');
    await tester.pump();
    await tester.tap(keyed('confirmName'));
    await tester.until(() => keyed('relaySetupDone').evaluate().isNotEmpty, 'the setup');
    await tester.pump(const Duration(seconds: 1));

    final token = server.lastRelayToken!;
    expect(find.textContaining(token).evaluate().length == 1, isTrue);
    expect(find.textContaining('TILDECK_SERVER=$address'), findsOneWidget);
    expect(find.textContaining('/v0.0.0/agent/docker-compose.yml'), findsOneWidget);
    expect((vault.relays.single.name, vault.relays.single.agentId), ('Office', 'agent-1'));
    expect(vault.relays.single.dataJson().toString().contains(token), isFalse);
    await tester.tap(keyed('copyRelayStep-2'));
    await tester.pump();
    expect(copied?.contains('TILDECK_AGENT_TOKEN=$token'), isTrue);
    expect(copied?.split('\n').last, 'TILDECK_ALLOW=', reason: 'only the user knows what it may reach');

    await tester.ensureVisible(keyed('relaySetupDone'));
    await tester.tap(keyed('relaySetupDone'));
    await tester.until(() => find.text(t.relayNeverConnected).evaluate().isNotEmpty, 'the agent in the list');
    expect(find.textContaining(token).evaluate().isEmpty, isTrue);
  });

  testWidgets('the list says how each agent is, and follows the server by itself', (tester) async {
    final vault = await signedInVault(tester, const [
      RelayEntry(id: 'r1', name: 'Office', agentId: 'agent-1'),
      RelayEntry(id: 'r2', name: 'Home', agentId: 'agent-2'),
      RelayEntry(id: 'r3', name: 'Old server', agentId: 'agent-gone'),
    ]);
    server.relays.addAll([
      agent('agent-1', 'Office', online: true, lastSeen: '2026-12-25T09:00:00Z'),
      agent('agent-2', 'Home', lastSeen: '2026-12-24T09:00:00Z'),
      agent('agent-9', 'Half added'),
    ]);
    await openPage(tester, vault);
    Finder inRow(String id, String text) => find.descendant(of: keyed('relay-$id'), matching: find.text(text));
    expect(inRow('agent-1', t.statusConnected), findsOneWidget);
    expect(inRow('agent-2', t.relayOfflineSince(momentText(t, DateTime.utc(2026, 12, 24, 9)))), findsOneWidget);
    expect(inRow('agent-gone', t.relayNotOnServer), findsOneWidget);
    expect(inRow('agent-9', t.relayNotInVault), findsOneWidget);

    server.relays[1]['online'] = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.until(() => inRow('agent-2', t.statusConnected).evaluate().isNotEmpty, 'the new state');

    server.offline = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.until(() => find.text(t.errorUnreachable).evaluate().isNotEmpty, 'the failure');
    expect(keyed('relay-agent-1'), findsOneWidget, reason: 'the last answer stays');
    server.offline = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.until(() => find.text(t.errorUnreachable).evaluate().isEmpty, 'the recovery');
  });

  testWidgets('removing an agent names who uses it, and stays when the server does not answer', (tester) async {
    final vault = await signedInVault(tester, [
      const RelayEntry(id: 'r1', name: 'Office', agentId: 'agent-1'),
      HostEntry.fromJson('nas', {'name': 'NAS', 'host': '10.0.0.5', 'username': 'ops', 'proxy_id': 'r1'}),
    ]);
    server.relays.add(agent('agent-1', 'Office'));
    await openPage(tester, vault);
    await tap(tester, 'removeRelay-agent-1');
    expect(find.text(t.relayRemoveTitle('Office')), findsOneWidget);
    expect(find.descendant(of: keyed('usedBy'), matching: find.textContaining('NAS')), findsOneWidget);

    server.offline = true;
    await tester.tap(keyed('confirmRemoveRelay'));
    await tester.until(() => keyed('dialogProblem').evaluate().isNotEmpty, 'the failure');
    expect(find.text(t.errorUnreachable), findsWidgets);
    expect(vault.relays, hasLength(1));

    server.offline = false;
    await tester.tap(keyed('confirmRemoveRelay'));
    await tester.until(() => find.text(t.relayNone).evaluate().isNotEmpty, 'the empty list');
    expect((server.relays.length, vault.relays.length), (0, 0));
  });

  for (final status in [404, 405]) {
    testWidgets('an agent stays when something before the server answers its removal with $status', (tester) async {
      final vault = await signedInVault(tester, const [RelayEntry(id: 'r1', name: 'Office', agentId: 'agent-1')]);
      server
        ..relays.add(agent('agent-1', 'Office'))
        ..notRemovedWith = status;
      await openPage(tester, vault);
      await tap(tester, 'removeRelay-agent-1');
      await tester.tap(keyed('confirmRemoveRelay'));
      await tester.until(() => keyed('dialogProblem').evaluate().isNotEmpty, 'the answer');
      expect((server.relays.length, vault.relays.length), (1, 1));
    });
  }

  testWidgets('an agent that the server did not remove, because the device is signed out, stays', (tester) async {
    final vault = await signedInVault(tester, const [RelayEntry(id: 'r1', name: 'Office', agentId: 'agent-1')]);
    server.relays.add(agent('agent-1', 'Office'));
    await openPage(tester, vault);
    server.expireToken(vault.account!.deviceId);
    await tap(tester, 'removeRelay-agent-1');
    await tester.tap(keyed('confirmRemoveRelay'));
    await tester.until(() => keyed('dialogProblem').evaluate().isNotEmpty, 'the refusal');
    expect(find.descendant(of: keyed('dialogProblem'), matching: find.text(t.relaySignedOut)), findsOneWidget);
    expect((server.relays.length, vault.relays.length), (1, 1));
  });

  testWidgets('a request that is never answered ends, and the list is asked for again', (tester) async {
    final vault = await signedInVault(tester);
    await openPage(tester, vault);
    final never = Completer<void>();
    server.duringAnswer = () => never.future;
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    server
      ..duringAnswer = null
      ..relays.add(agent('agent-1', 'Office'));
    await tester.pump(const Duration(seconds: 15));
    await tester.pump();
    expect(find.text(t.errorUnreachable), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.until(() => keyed('relay-agent-1').evaluate().isNotEmpty, 'the next answer');
    expect(find.text(t.errorUnreachable), findsNothing);
    never.complete();
  });

  testWidgets(
    'the command that gets the files keeps an existing one, and leaves no partial one',
    skip: Platform.isWindows,
    (tester) async {
      final vault = await signedInVault(tester);
      await openPage(tester, vault);
      await tap(tester, 'addRelay');
      await tester.enterText(keyed('newName'), 'Office');
      await tester.pump();
      await tester.tap(keyed('confirmName'));
      await tester.until(() => keyed('relaySetupDone').evaluate().isNotEmpty, 'the setup');
      final command = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((shown) => shown.data!)
          .firstWhere((lines) => lines.contains('curl'));

      await tester.runAsync(() async {
        final home = await Directory.systemTemp.createTemp('tildeck-agent-setup');
        addTearDown(() => home.delete(recursive: true));
        final compose = File('${home.path}/tildeck-agent/docker-compose.yml');
        final values = File('${home.path}/tildeck-agent/.env');
        final online = File('${home.path}/online');
        final curl = await File('${home.path}/bin/curl').create(recursive: true);
        await curl.writeAsString('#!/bin/sh\necho downloaded > docker-compose.yml.part\ntest -e "\$HOME/online"\n');
        await Process.run('chmod', ['+x', curl.path]);
        Future<int> run() async => (await Process.run(
          'sh',
          ['-c', command],
          environment: {'HOME': home.path, 'PATH': '${home.path}/bin:${Platform.environment['PATH']}'},
        )).exitCode;

        expect(await run(), isNot(0));
        expect((compose.existsSync(), values.existsSync()), (false, false));
        await online.create();
        expect(await run(), 0);
        expect((await compose.readAsString(), await values.readAsString()), ('downloaded\n', ''));
        await compose.writeAsString('mine');
        await values.writeAsString('filled in');
        expect(await run(), 0);
        expect((await compose.readAsString(), await values.readAsString()), ('mine', 'filled in'));
      });
    },
  );

  testWidgets('a refusal and a failed save are told, and the server keeps no agent that was not saved', (tester) async {
    final vault = await signedInVault(tester);
    await openPage(tester, vault);
    Future<void> add() async {
      await tap(tester, 'addRelay');
      await tester.enterText(keyed('newName'), 'Office');
      await tester.pump();
      await tester.tap(keyed('confirmName'));
      await tester.pump();
    }

    for (final (code, text) in [
      ('relay_disabled', t.errRelayTurnedOff),
      ('relay_too_many_agents', t.relayTooMany),
      ('email_not_verified', t.relayEmailNotConfirmed),
    ]) {
      server.refusesRelays = code;
      await add();
      await tester.until(() => find.text(text).evaluate().isNotEmpty, code);
    }
    server.refusesRelays = null;
    server.duringAnswer = () async {
      if (server.paths.last == '/api/relay/agents' && server.relays.isNotEmpty) vault.lock();
    };
    await add();
    await tester.until(() => vault.status == VaultStatus.locked, 'the lock');
    server.duringAnswer = null;
    await tester.until(() => server.relays.isEmpty, 'the agent to be taken back');
    expect(keyed('relaySetupDone'), findsNothing);
    expect(await tester.runAsync(() => vault.unlock(password)), isTrue);
    await tester.until(() => find.text(t.relayNone).evaluate().isNotEmpty, 'the list after the unlock');
    expect(vault.relays, isEmpty);
  });

  testWidgets('nothing that the server made up reaches the commands to run', (tester) async {
    final vault = await signedInVault(tester);
    await openPage(tester, vault);
    Future<void> add() async {
      await tap(tester, 'addRelay');
      await tester.enterText(keyed('newName'), 'Office');
      await tester.pump();
      await tester.tap(keyed('confirmName'));
      await tester.pump();
    }

    for (final version in ['1.2.3; touch x', '1.2.3/../../../../other/repo/main', '1.2.3\ntouch x', '']) {
      server.version = version;
      await add();
      await tester.until(() => find.text(t.errorNotTildeck).evaluate().isNotEmpty, 'the refusal of "$version"');
      expect((keyed('relaySetupDone').evaluate().length, server.relays.length), (0, 0));
      server.version = '1.2.3';
      server.refusesRelays = 'relay_disabled';
      await add();
      await tester.until(() => find.text(t.errorNotTildeck).evaluate().isEmpty, 'the next answer');
      server.refusesRelays = null;
    }
    server.afterRelayToken = '\nCOMPOSE_FILE=other.yml';
    await add();
    await tester.until(() => find.text(t.vaultNotCreated).evaluate().isNotEmpty, 'the refusal of the token');
    await tester.until(() => server.relays.isEmpty, 'the agent to be taken back');
    expect((keyed('relaySetupDone').evaluate().length, vault.relays.length), (0, 0));
  });

  testWidgets('the token leaves the page when the vault locks', (tester) async {
    final vault = await signedInVault(tester);
    await openPage(tester, vault);
    await tap(tester, 'addRelay');
    await tester.enterText(keyed('newName'), 'Office');
    await tester.pump();
    await tester.tap(keyed('confirmName'));
    await tester.until(() => keyed('relaySetupDone').evaluate().isNotEmpty, 'the setup');
    vault.lock();
    await tester.pump();
    expect(find.textContaining(server.lastRelayToken!).evaluate().isEmpty, isTrue);
    expect(await tester.runAsync(() => vault.unlock(password)), isTrue);
    await tester.until(() => keyed('relay-agent-1').evaluate().isNotEmpty, 'the agent');
    expect(keyed('relaySetupDone'), findsNothing);
  });

  testWidgets('without an account an agent is chosen and removed in the field of a host', (tester) async {
    final vault = await tester.vaultWith(const [RelayEntry(id: 'r1', name: 'Office', agentId: 'agent-1')]);
    String? chosen = 'r1';
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) =>
                ProxyField(vault: vault, value: chosen, onChanged: (value) => setState(() => chosen = value)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.relayOption('Office')), findsOneWidget);
    await tester.tapKey('removeRelay');
    await tester.tapKey('confirmRemoveRelay');
    expect((vault.relays.length, chosen), (0, null));
    expect(find.text(t.noProxy), findsOneWidget);
    expect(keyed('addProxy'), findsOneWidget);
  });

  testWidgets('a server that has no relay agents does not offer them', (tester) async {
    server.relaysAvailable = true;
    server.older = true;
    final vault = (await tester.runAsync(() async => (await registered()).$1.handOver()))!;
    final details = await tester.runAsync(
      () => SyncServer(address, client: server.client).account(vault.account!.token),
    );
    expect(details!.relaysAvailable, isFalse);
  });
}
