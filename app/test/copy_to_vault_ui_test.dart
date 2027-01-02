import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/known_hosts.dart' show KnownHost;
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/ui/copy_to_vault.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/vault/copy_between_vaults.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

void main() {
  Future<void> showRules(WidgetTester tester, PersonalVault vault) async {
    tester.window(desktopWindow);
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    await tester.pumpWidget(
      localized(
        PortForwardsPage(
          vault: vault,
          settings: DeviceSettingsStore(),
          manager: manager,
          connect: (_, _) =>
              ({required attended}) async => throw StateError('nothing connects here'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> copyFromMenu(WidgetTester tester, String host) async {
    await tester.tapKey('hostMenu-$host');
    await tester.tapKey('hostCopyToVault');
  }

  Future<void> confirm(WidgetTester tester, TeamDevice device) async {
    await tester.tapKey('confirmCopy');
    await tester.runAsync(device.sync);
    await tester.pumpAndSettle();
  }

  testWidgets('a host goes into the shared vault without its password, and undo takes it out', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([], personal: [web]);
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, 'web');
    expect(find.descendant(of: byKey('vaultOfEntry'), matching: find.text('Production')), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(byKey('copySecret-password-web')).value, isFalse);
    await confirm(tester, dana);
    final copy = dana.shared.hosts.single;
    expect((copy.name, copy.password, copy.id == web.id), ('web', null, false));
    expect(dana.vault.hosts.single.password == web.password, isTrue);
    expect(find.textContaining('Copied to'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.saved();
    await tester.runAsync(dana.sync);
    expect(dana.shared.hosts, isEmpty);
    expect(dana.vault.hosts, hasLength(1));
  });

  testWidgets('a ticked password goes along, and cancel copies nothing', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([web]);
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, dana.refTo(web));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(dana.vault.hosts, isEmpty);
    await copyFromMenu(tester, dana.refTo(web));
    await tester.tapKey('copySecret-password-web');
    await confirm(tester, dana);
    expect(dana.vault.hosts.single.password == web.password, isTrue);
  });

  testWidgets('the databases of a host come along, and undo takes them out too', (tester) async {
    final database = DatabaseEntry(
      id: 'db',
      hostId: 'web',
      kind: DatabaseKind.postgres,
      port: 5432,
      username: 'app',
      password: testSecret(),
      database: 'shop',
    );
    final dana = await tester.withSharedVault([], personal: [sampleHost('web'), database]);
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, 'web');
    expect(find.textContaining('app@web/shop (PostgreSQL 5432)'), findsNWidgets(2));
    expect(tester.widget<CheckboxListTile>(byKey('copySecret-password-db')).value, isFalse);
    await confirm(tester, dana);
    final copy = dana.shared.databasesOn(dana.shared.hosts.single.id).single;
    expect((copy.database, copy.password), ('shop', null));
    await tester.tap(find.text('Undo'));
    await tester.saved();
    await tester.runAsync(dana.sync);
    expect(dana.shared.everything.whereType<DatabaseEntry>(), isEmpty);
    expect(dana.vault.databasesOn('web'), hasLength(1));
  });

  testWidgets('the own sign-in details of the user are copied, and undo takes them out too', (tester) async {
    final web = sampleHost('web').copyWith(ownSignIn: () => true);
    final dana = await tester.withSharedVault([web]);
    final from = dana.shared;
    final own = OwnSignInForSharedHostEntry(
      id: 'own',
      ownAccount: from.account,
      vault: from.vaultId,
      hostId: 'web',
      username: 'dana',
      password: testSecret(),
      serverKey: const KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:server'),
    );
    await tester.runAsync(() async {
      await dana.vault.put(own);
      await dana.teams.createSharedVault(dana.team.id, 'Customers');
    });
    final customers = dana.vault.sharedVaults.singleWhere((vault) => vault.name == 'Customers');
    late BuildContext context;
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: Builder(
            builder: (inner) {
              context = inner;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    copyToVaultWithDialog(context, from, [web]).ignore();
    await tester.pumpAndSettle();
    await tester.choose('chooseVault', 'Customers');
    await tester.tapKey('confirmCopy');
    await tester.until(() => customers.hosts.isNotEmpty, 'the copy');
    await tester.saved();
    final details = dana.vault.ownSignInFor(customers, customers.hosts.single.id)!;
    expect((details.password == own.password, details.serverKey!.fingerprint), (true, 'SHA256:server'));
    await tester.tap(find.text('Undo'));
    await tester.saved();
    await tester.until(() => dana.vault.ownSignInFor(customers, details.hostId) == null, 'the undo');
    expect(customers.hosts, isEmpty);
    expect(dana.vault.everything.whereType<OwnSignInForSharedHostEntry>().single.id, 'own');
    await tester.closeWorldOf(dana);
  });

  testWidgets('a key comes along only while its private key is ticked', (tester) async {
    final key = KeyEntry(id: 'key', name: 'laptop key', privateKey: testSecret());
    final web = HostEntry(
      id: 'web',
      name: 'web',
      host: 'web.example.com',
      username: 'ops',
      auth: HostAuth.key,
      keyId: key.id,
    );
    final dana = await tester.withSharedVault([], personal: [key, web]);
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, 'web');
    expect(find.text('Comes along'), findsNothing);
    await tester.tapKey('copySecret-privateKey-key');
    expect(find.text('Comes along'), findsOneWidget);
    await confirm(tester, dana);
    expect(dana.shared.keys.single.name, 'laptop key');
    expect(dana.shared.hosts.single.keyId, dana.shared.keys.single.id);
  });

  testWidgets('with two other vaults the target is chosen', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([], personal: [web]);
    await tester.runAsync(() => dana.teams.createSharedVault(dana.team.id, 'Customers'));
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, 'web');
    await tester.choose('chooseVault', 'Customers');
    await confirm(tester, dana);
    final byName = {for (final vault in dana.vault.sharedVaults) vault.name: vault.hosts.length};
    expect(byName, {'Production': 0, 'Customers': 1});
  });

  testWidgets('the dialog closes when the vault to copy to is gone', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([], personal: [web]);
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, 'web');
    expect(byKey('confirmCopy'), findsOneWidget);
    await tester.runAsync(() => dana.teams.deleteSharedVault(dana.team.id, dana.shared.vaultId));
    await tester.pumpAndSettle();
    expect(byKey('confirmCopy'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the dialog says that a relay agent stays behind', (tester) async {
    const relay = RelayEntry(id: 'relay', name: 'office', agentId: 'agent');
    const web = HostEntry(id: 'web', name: 'web', host: 'web.example.com', username: 'ops', proxyId: 'relay');
    final dana = await tester.withSharedVault([], personal: [relay, web]);
    await tester.showHosts(dana.vault);
    await copyFromMenu(tester, 'web');
    expect(find.textContaining('a relay agent cannot be in a shared vault'), findsOneWidget);
    await confirm(tester, dana);
    expect(dana.shared.hosts.single.proxyId, isNull);
  });

  testWidgets('a reader copies nothing out, and nothing goes into a vault that is only read', (tester) async {
    final web = sampleHost('web'), own = sampleHost('own');
    final noam = await tester.withSharedVault([web], role: TeamRole.reader, personal: [own]);
    expect(mayCopyFrom(noam.shared), isFalse);
    expect(mayCopyFrom(noam.vault), isFalse);
    expect(CopyPlan.of(noam.shared, [web]).chosen, isEmpty);
    await tester.showHosts(noam.vault);
    for (final host in [noam.refTo(web), 'own']) {
      await tester.tapKey('hostMenu-$host');
      expect(byKey('hostCopyToVault'), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
    }
  });

  group('the port forwards page', () {
    final web = sampleHost('web');
    final rule = PortForwardEntry(
      id: 'rule',
      name: 'database',
      hostId: web.id,
      bindPort: 5432,
      destHost: 'db',
      destPort: 5432,
    );
    const other = PortForwardEntry(
      id: 'other',
      name: 'proxy',
      hostId: 'web',
      bindPort: 1080,
      kind: ForwardKind.dynamic,
    );

    testWidgets('copies a rule with its host', (tester) async {
      final dana = await tester.withSharedVault([], personal: [web, rule]);
      await showRules(tester, dana.vault);
      await tester.tapKey('forwardMenu-database');
      await tester.tapKey('forwardCopyToVault');
      await confirm(tester, dana);
      expect(dana.shared.forwards.single.hostId, dana.shared.hosts.single.id);
    });

    testWidgets('copies the selected rules of one vault, and not of two at once', (tester) async {
      final dana = await tester.withSharedVault([web, other], personal: [web, rule]);
      await showRules(tester, dana.vault);
      await tester.longPress(find.text('database'));
      await tester.pumpAndSettle();
      expect(byKey('copyToVaultSelected'), findsOneWidget);
      await tester.tap(find.text('proxy'));
      await tester.pumpAndSettle();
      expect(byKey('copyToVaultSelected'), findsNothing);
      await tester.tap(find.text('proxy'));
      await tester.pumpAndSettle();
      await tester.tapKey('copyToVaultSelected');
      await confirm(tester, dana);
      expect(dana.shared.forwards.map((rule) => rule.name), ['database', 'proxy']);
    });

    testWidgets('offers no copy without another vault or to a reader', (tester) async {
      await showRules(tester, await tester.vaultWith([web, rule]));
      await tester.tapKey('forwardMenu-database');
      expect(byKey('forwardCopyToVault'), findsNothing);
      final noam = await tester.withSharedVault([web, rule], role: TeamRole.reader);
      await showRules(tester, noam.vault);
      await tester.tapKey('forwardMenu-database');
      expect(byKey('forwardCopyToVault'), findsNothing);
    });
  });
}
