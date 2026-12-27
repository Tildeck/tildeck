import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

Widget page(PersonalVault vault, ForwardManager manager, {RuleConnect? connect, DeviceSettingsStore? settings}) =>
    MaterialApp(
      theme: buildTheme(Brightness.light),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: PortForwardsPage(
        vault: vault,
        settings: settings ?? DeviceSettingsStore(),
        manager: manager,
        connect: (_, _) => connect ?? ({required attended}) async => throw const SocketException('unreachable'),
      ),
    );

/// Real file and network work finishes outside the fake clock.
Future<void> waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

void main() {
  test('a rule is stored as data and read back', () {
    const rule = PortForwardEntry(
      id: 'f1',
      name: 'Socks',
      hostId: 'h1',
      kind: ForwardKind.dynamic,
      bindHost: '0.0.0.0',
      bindPort: 1080,
    );
    final back = VaultEntry.fromJson('f1', rule.type, rule.dataJson()) as PortForwardEntry;
    expect(back.kind, ForwardKind.dynamic);
    expect(back.bindHost, '0.0.0.0');
    expect(back.bindPort, 1080);
    expect(back.summary, 'SOCKS5 0.0.0.0:1080');
    const local = PortForwardEntry(id: 'f2', name: 'db', hostId: 'h1', bindPort: 5433, destHost: 'db', destPort: 5432);
    expect(local.summary, '5433 → db:5432');
  });

  testWidgets('a rule is added in the editor, and a failure to start is shown', (tester) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-forwards')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      await v.put(const HostEntry(id: 'h1', name: 'Web 01', host: 'web.example.com', username: 'deploy'));
      return v;
    }))!;
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    await tester.pumpWidget(page(vault, manager));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('addForward')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('forwardName')), 'Postgres');
    await tester.enterText(find.byKey(const ValueKey('forwardBindPort')), '99999');
    await tester.enterText(find.byKey(const ValueKey('forwardDestPort')), '5432');
    await tester.tap(find.byKey(const ValueKey('saveForward')));
    await tester.pumpAndSettle();
    expect(vault.forwards, isEmpty, reason: 'an invalid port is not saved');

    await tester.enterText(find.byKey(const ValueKey('forwardBindPort')), '5433');
    await tester.tap(find.byKey(const ValueKey('saveForward')));
    await waitFor(tester, () => find.byKey(const ValueKey('saveForward')).evaluate().isEmpty);
    final rule = vault.forwards.single;
    expect(rule.hostId, 'h1');
    expect(rule.kind, ForwardKind.local);
    expect(rule.bindHost, '127.0.0.1', reason: 'only this device by default');
    expect(rule.summary, '5433 → localhost:5432');
    expect(find.byKey(const ValueKey('forward-Postgres')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('forwardSwitch-Postgres')));
    await waitFor(tester, () => manager.problemOf(rule.id) != null);
    expect(manager.active(rule.id), isNull);
    expect(manager.problemOf(rule.id), ForwardProblem.connectFailed);
    final status = tester.widget<Text>(find.byKey(const ValueKey('forwardStatus-Postgres')));
    expect(status.data, contains('Could not connect to the host.'));
  });

  testWidgets('a rule says why it failed, starts on a double click, and is duplicated and deleted with undo', (
    tester,
  ) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-forwards')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      await v.put(const HostEntry(id: 'h1', name: 'Web 01', host: 'web.example.com', username: 'deploy'));
      await v.put(
        const HostEntry(id: 'h2', name: 'Switch', host: 'sw', username: '', protocol: ConnectionProtocol.telnet),
      );
      await v.put(
        const PortForwardEntry(id: 'f1', name: 'Grafana', hostId: 'h1', bindPort: 3000, destHost: 'g', destPort: 3000),
      );
      return v;
    }))!;
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    final settings = DeviceSettingsStore();
    await tester.pumpWidget(
      page(
        vault,
        manager,
        settings: settings,
        connect: ({required attended}) async =>
            throw const ConnectException(ConnectProblem.authFailed, null, 'bastion'),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('forwardStatus-Grafana'));
    await tester.tap(card);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(card).data, contains('At bastion: The server rejected the username'));

    await tester.tap(find.byKey(const ValueKey('forwardMenu-Grafana')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('duplicateForward')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('forwardHost')));
    await tester.pumpAndSettle();
    expect(find.text('Switch'), findsNothing, reason: 'Telnet carries no forwarding');
    await tester.tap(find.text('Web 01').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('forwardBindPort')), '3001');
    await tester.ensureVisible(find.byKey(const ValueKey('forwardAutoStart')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('forwardAutoStart')));
    await tester.tap(find.byKey(const ValueKey('saveForward')));
    await waitFor(tester, () => find.byKey(const ValueKey('saveForward')).evaluate().isEmpty);
    final copy = vault.forwards.singleWhere((r) => r.id != 'f1');
    expect((copy.name, copy.bindPort), ('Grafana (copy)', 3001));
    expect(settings.value.forwardsAtStart, {copy.id});
    expect(copy.autoStart, isFalse, reason: 'other devices do not start it');

    await tester.tap(find.byKey(const ValueKey('forwardMenu-Grafana')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await waitFor(tester, () => find.text('Undo').evaluate().isNotEmpty);
    expect(vault.entry<PortForwardEntry>('f1'), isNull);
    await tester.tap(find.text('Undo'));
    await waitFor(tester, () => vault.entry<PortForwardEntry>('f1') != null);
    expect(vault.entry<PortForwardEntry>('f1')!.bindPort, 3000);
  });

  test('a forwarded page opens at the address this device listens on', () {
    PortForwardEntry on(String address) =>
        PortForwardEntry(id: '', name: '', hostId: '', bindHost: address, bindPort: 1);
    expect('${forwardedPage(on('0.0.0.0'), 8080)}', 'http://localhost:8080');
    expect('${forwardedPage(on('192.168.1.5'), 8080)}', 'http://192.168.1.5:8080');
  });

  final env = Platform.environment;
  testWidgets(
    'a rule set to start with the app runs once the vault opens',
    skip: env['TILDECK_TEST_SSH_HOST'] == null,
    (tester) async {
      final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-forwards')))!;
      addTearDown(() => dir.delete(recursive: true));
      final master = testSecret();
      late int port;
      final vault = (await tester.runAsync(() async {
        final free = await ServerSocket.bind('127.0.0.1', 0);
        port = free.port;
        await free.close();
        final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
        await v.load();
        await v.create(master);
        await v.put(
          HostEntry(
            id: 'h1',
            name: 'Web 01',
            host: env['TILDECK_TEST_SSH_HOST']!,
            port: int.parse(env['TILDECK_TEST_SSH_PORT'] ?? '2222'),
            username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
            password: env['TILDECK_TEST_SSH_PASSWORD'],
          ),
        );
        await v.put(
          PortForwardEntry(
            id: 'f1',
            name: 'auto',
            hostId: 'h1',
            bindPort: port,
            destHost: '127.0.0.1',
            destPort: 2222,
            autoStart: true,
          ),
        );
        return v;
      }))!;
      await tester.pumpWidget(
        TildeckApp(
          vault: vault,
          commonPasswords: CommonPasswords({}),
          checker: ServerChecker(),
          connector: SshConnector(knownHosts: MemoryKnownHosts()),
          showKeyBar: false,
          initialLocale: const Locale('en'),
        ),
      );
      final trust = find.byKey(const ValueKey('trustHostKey'));
      for (var i = 0; i < 500 && trust.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(trust);
      Socket? socket;
      for (var i = 0; i < 300 && socket == null; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          try {
            socket = await Socket.connect('127.0.0.1', port);
          } on SocketException {
            return;
          }
        });
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(socket, isNotNull);
      socket!.destroy();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
