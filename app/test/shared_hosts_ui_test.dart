import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/ui/connect_host.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/command_store.dart';
import 'package:tildeck/vault/device_keys.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_device_keys.dart';
import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'shell_harness.dart' show Shell, telnetHost;
import 'teams_support.dart';
import 'test_secrets.dart';

void main() {
  Future<BuildContext> pump(WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: Builder(
            builder: (inside) {
              context = inside;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return context;
  }

  testWidgets('the hosts of every vault are listed, and the switcher shows one vault', (tester) async {
    final web = sampleHost('web'), home = sampleHost('home');
    final dana = await tester.withSharedVault([web], personal: [home]);
    await tester.showHosts(dana.vault);
    expect(byKey('host-home'), findsOneWidget);
    expect(byKey('host-${dana.refTo(web)}'), findsOneWidget);
    expect(byKey('vaultBadge-${dana.shared.vaultId}'), findsOneWidget);
    await tester.tapKey('showVault-personal');
    expect(byKey('host-${dana.refTo(web)}'), findsNothing);
    await tester.tapKey('showVault-${dana.shared.vaultId}');
    expect(byKey('host-home'), findsNothing);
    expect(byKey('host-${dana.refTo(web)}'), findsOneWidget);
  });

  testWidgets('without a team the hosts page says nothing about vaults', (tester) async {
    await tester.showHosts(await tester.vaultWith([sampleHost('home')]));
    expect(byKey('vaultSwitcher'), findsNothing);
    expect(byKey('vaultHeading-personal'), findsNothing);
  });

  testWidgets('a new host goes to the vault that is shown, and a reader cannot add one there', (tester) async {
    final dana = await tester.withSharedVault([sampleHost('web')]);
    await tester.showHosts(dana.vault);
    await tester.tapKey('showVault-${dana.shared.vaultId}');
    await tester.tapKey('addHost');
    expect(find.descendant(of: byKey('chooseVault'), matching: find.text('Production')), findsOneWidget);

    final noam = await tester.withSharedVault([sampleHost('web')], role: TeamRole.reader);
    await tester.showHosts(noam.vault);
    expect(byKey('importHosts'), findsOneWidget);
    await tester.tapKey('showVault-${noam.shared.vaultId}');
    expect(tester.widget<ButtonStyleButton>(byKey('addHost')).onPressed, isNull);
    expect(tester.widget<ButtonStyleButton>(byKey('newGroup')).onPressed, isNull);
    expect(byKey('importHosts'), findsNothing, reason: 'an import goes to the personal vault');
  });

  testWidgets('the commands of a shared host go when it is deleted', (tester) async {
    final web = sampleHost('web'), db = sampleHost('db');
    final dana = await tester.withSharedVault([web, db]);
    await tester.runAsync(() async {
      final store = CommandStore(dana.vault)
        ..add(dana.refTo(web), 'uptime')
        ..add(dana.refTo(db), 'pg_isready');
      await store.save();
      expect(dana.vault.commandHistories, hasLength(2));
      await dana.shared.delete('web');
      await dana.sync();
      await store.save();
      expect(dana.vault.commandHistories.single.hostId, dana.refTo(db));
      store.dispose();
    });
  });

  testWidgets('a reader connects and never gets an editor', (tester) async {
    final web = sampleHost('web');
    final noam = await tester.withSharedVault([web], role: TeamRole.reader);
    final opened = await tester.showHosts(noam.vault);
    await tester.tapKey('hostMenu-${noam.refTo(web)}');
    expect(byKey('hostEdit'), findsNothing);
    expect(byKey('hostDelete'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.tapKey('host-${noam.refTo(web)}');
    expect(opened.single.hostId, noam.refTo(web));
    expect(opened.single.password, web.password);
  });

  testWidgets('the same id in two vaults stays two hosts, also while the vault is locked', (tester) async {
    final shared = sampleHost('web', name: 'Shared'), own = sampleHost('web', name: 'Own');
    final dana = await tester.withSharedVault([shared], personal: [own]);
    final ref = dana.refTo(shared);
    expect(dana.vault.placeOf(ref)?.host.name, 'Shared');
    expect(dana.vault.placeOf('web')?.host.name, 'Own');
    dana.vault.lock();
    expect(dana.vault.placeOf(ref), isNull);
    await tester.runAsync(dana.unlock);
    expect(dana.vault.placeOf(ref)?.host.name, 'Shared');
    final context = await pump(tester);
    final again = await connectionTargetFor(context, dana.shared, dana.vault.placeOf(ref)!.host);
    expect((again?.hostId, again?.sharedVault, again?.password), (ref, dana.shared.vaultId, shared.password));
  });

  group('a shared host without a password or a key', () {
    final host = HostEntry(id: 'open', name: 'Open', host: 'open.example.com', username: 'deploy');
    final own = KeyEntry(id: 'mine', name: 'Mine', privateKey: testSecret(), publicKey: 'ssh-ed25519 AAAA');

    testWidgets('takes a key of the user and remembers it for that host only', (tester) async {
      final other = HostEntry(id: 'other', name: 'Other', host: 'other.example.com', username: 'deploy');
      final noam = await tester.withSharedVault([host, other], role: TeamRole.reader, personal: [own]);
      await tester.runAsync(() => noam.vault.rememberOwnKey(noam.shared, host.id, own.id));
      expect(noam.vault.ownKeyFor(noam.shared, host.id)?.id, own.id);
      expect(noam.vault.ownKeyFor(noam.shared, other.id), isNull);
      expect(noam.shared.entry<KeyEntry>(own.id), isNull, reason: 'the key itself stays in the personal vault');
    });

    testWidgets('offers no other key when the remembered one is on another device', (tester) async {
      final chips = FakeChips();
      final noam = await tester.withSharedVault([host], role: TeamRole.reader);
      late KeyEntry elsewhere;
      await tester.runAsync(() async {
        final here = DeviceKeys.attach(noam.vault, chips, DeviceSettingsStore());
        final phone = DeviceKeys.attach(noam.vault, FakeChips(), DeviceSettingsStore());
        elsewhere = await phone.create('Phone');
        phone.detach();
        here.detach();
        final keys = DeviceKeys.attach(noam.vault, chips, DeviceSettingsStore());
        await keys.create('Laptop');
        await noam.vault.rememberOwnKey(noam.shared, host.id, elsewhere.id);
      });
      final context = await pump(tester);
      ConnectionTarget? target;
      await tester.runAsync(() async {
        connectionTargetFor(context, noam.shared, host).then((found) => target = found).ignore();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(byKey('signInConnect'), findsOneWidget);
      await tester.type('askPassword', testSecret());
      await tester.tapKey('signInConnect');
      expect((target?.signers.length, target?.password == null), (0, false));
    });

    testWidgets('asks for a password at every connection and keeps none', (tester) async {
      final noam = await tester.withSharedVault([host], role: TeamRole.editor);
      for (var i = 0; i < 2; i++) {
        final context = await pump(tester);
        ConnectionTarget? target;
        connectionTargetFor(context, noam.shared, host).then((found) => target = found).ignore();
        await tester.pumpAndSettle();
        expect(byKey('saveSignIn'), findsNothing);
        await tester.type('askPassword', testSecret());
        await tester.tapKey('signInConnect');
        expect(target?.password, isNotNull);
      }
      expect(noam.shared.entry<HostEntry>(host.id)?.password, isNull);
    });

    testWidgets('a host that brings its own password never offers the keys of the user', (tester) async {
      final web = sampleHost('web');
      final noam = await tester.withSharedVault([web], role: TeamRole.reader, personal: [own]);
      await tester.runAsync(() => noam.vault.rememberOwnKey(noam.shared, web.id, own.id));
      final context = await pump(tester);
      final target = await connectionTargetFor(context, noam.shared, web);
      expect((target?.password, target?.usesKey), (web.password, false));
    });
  });

  group('the key of a shared server', () {
    const first = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:first');
    const second = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:second');
    final web = sampleHost('web');

    testWidgets('that an editor trusts is trusted for everyone, and only an editor replaces it', (tester) async {
      final world = await tester.teamWorld();
      final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
      await tester.runAsync(() async {
        await dana.createTeam();
        await dana.shared.put(web);
        await dana.add(noam, TeamRole.reader);
        final address = ('web.example.com', 22, sharedVault: dana.shared.vaultId);
        final ofDana = VaultKnownHosts(dana.vault), ofNoam = VaultKnownHosts(noam.vault);
        await ofDana.trust(address, first);
        await dana.sync();
        await noam.sync();
        expect((await ofNoam.check(address, first)).status, HostKeyStatus.trusted);
        final changed = await ofNoam.check(address, second);
        expect((changed.status, changed.mayTrust), (HostKeyStatus.changed, false));
        await ofNoam.trust(address, second);
        expect((await ofNoam.check(address, second)).status, HostKeyStatus.changed);
        expect((await ofDana.check(address, second)).mayTrust, isTrue);
        await ofDana.trust(address, second);
        await dana.sync();
        await noam.sync();
        expect((await ofNoam.check(address, second)).status, HostKeyStatus.trusted);
      });
    });

    testWidgets('that was trusted twice for one address is replaced everywhere', (tester) async {
      final dana = await tester.withSharedVault([web]);
      await tester.runAsync(() async {
        for (final (id, host) in [('a', 'web.example.com'), ('b', 'WEB.example.com')]) {
          await dana.shared.put(
            KnownHostEntry(id: id, host: host, port: 22, keyType: first.type, fingerprint: first.fingerprint),
          );
        }
        final known = VaultKnownHosts(dana.vault);
        final address = ('web.example.com', 22, sharedVault: dana.shared.vaultId);
        await known.trust(address, second);
        expect(dana.shared.knownHosts.single.fingerprint, second.fingerprint);
        expect((await known.check(address, second)).status, HostKeyStatus.trusted);
      });
    });

    testWidgets('that a reader meets first is kept in their own vault', (tester) async {
      final noam = await tester.withSharedVault([web], role: TeamRole.reader);
      await tester.runAsync(() async {
        final known = VaultKnownHosts(noam.vault);
        final address = ('web.example.com', 22, sharedVault: noam.shared.vaultId);
        await known.trust(address, first);
        expect((await known.check(address, first)).status, HostKeyStatus.trusted);
        expect(noam.shared.knownHosts, isEmpty);
        expect(noam.vault.knownHosts, isEmpty);
        expect(noam.vault.readerKnownHosts, hasLength(1));
      });
    });
  });

  testWidgets('a tab of a shared host lives through a lock, and connects again', (tester) async {
    final web = telnetHost('web');
    final dana = await tester.withSharedVault([web]);
    final ref = dana.refTo(web), vaultId = dana.shared.vaultId;
    final vault = await tester.outside(dana.handOver);
    final shell = await Shell.start(tester, opened: (vault: vault, password: teamPassword));
    await shell.until(() => shell.shows('host-$ref'), 'the shared host');
    await shell.tap('host-$ref');
    await shell.until(() => shell.connector.opened['web.test']?.length == 1, 'the connection');
    await shell.lock();
    expect(shell.shows('host-$ref'), isFalse);
    await shell.unlock();
    await shell.until(() => vault.sharedVaults.any((shared) => shared.vaultId == vaultId), 'the shared vault');
    shell.connector.last('web.test').hangUp();
    await shell.until(() => shell.shows('reconnectNow'), 'the end of the connection');
    await shell.tap('reconnectNow');
    expect(shell.connector.opened['web.test'], hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a session outlives its vault without offering what the personal vault has', (tester) async {
    final web = telnetHost('web'), secret = testSecret();
    final dana = await tester.withSharedVault(
      [web],
      personal: [IdentityEntry(id: 'own', name: 'Own', username: 'root', password: secret)],
    );
    final ref = dana.refTo(web);
    final vault = await tester.outside(dana.handOver);
    final shell = await Shell.start(tester, opened: (vault: vault, password: teamPassword));
    await shell.until(() => shell.shows('host-$ref'), 'the shared host');
    await shell.tap('host-$ref');
    await shell.until(() => shell.connector.opened['web.test']?.length == 1, 'the connection');
    await tester.runAsync(vault.sharedVaults.single.deleteFromDevice);
    vault.showShared(const []);
    await shell.settle();
    final panel = tester.widget<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false));
    expect((panel.identities.length, panel.mayShowPasswords, panel.onSignInAgain), (0, false, null));
    expect(shell.connector.last('web.test').closed, isFalse);
    expect(tester.takeException(), isNull);
  });
}
