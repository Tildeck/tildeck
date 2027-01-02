import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_clouds.dart';
import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'test_secrets.dart';

void main() {
  const password = 'copySecret-password-web';

  Future<void> moveFromMenu(WidgetTester tester, String host) async {
    await tester.tapKey('hostMenu-$host');
    await tester.tapKey('hostMoveToVault');
  }

  Future<void> moveGroupFromMenu(WidgetTester tester, String group) async {
    await tester.tapKey('groupMenu-$group');
    await tester.tapKey('groupMoveToVault');
  }

  bool mayConfirm(WidgetTester tester) => tester.widget<FilledButton>(byKey('confirmMove')).onPressed != null;

  testWidgets('a host moves with its password, without undo', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([], personal: [web]);
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, 'web');
    expect(tester.widget<CheckboxListTile>(byKey(password)).value, isTrue);
    await tester.tapKey('confirmMove');
    expect(byKey('confirmMove'), findsNothing);
    expect(find.textContaining('Moved to'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    expect(dana.vault.hosts, isEmpty);
    expect(dana.shared.hosts.single.password == web.password, isTrue);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a password that is not ticked is named as lost', (tester) async {
    final dana = await tester.withSharedVault([], personal: [sampleHost('web')]);
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, 'web');
    expect(find.text('Deleted, and not moved'), findsNothing);
    await tester.tapKey(password);
    expect(find.text('Deleted, and not moved'), findsOneWidget);
  });

  testWidgets('a user name alone is not moved to the personal vault, and the host is named', (tester) async {
    final web = sampleHost('web').copyWith(ownSignIn: () => true);
    final dana = await tester.withSharedVault([web]);
    final own = OwnSignInForSharedHostEntry(
      id: 'own',
      ownAccount: dana.shared.account,
      vault: dana.shared.vaultId,
      hostId: 'web',
      username: 'dana',
    );
    await tester.runAsync(() => dana.vault.put(own));
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, dana.refTo(web));
    expect(find.text('Your own sign-in details for \u2068web\u2069'), findsOneWidget);
  });

  testWidgets('a key that other hosts use comes with a warning that names them', (tester) async {
    final key = KeyEntry(id: 'key', name: 'laptop key', privateKey: testSecret());
    HostEntry withKey(String id) => sampleHost(id).copyWith(auth: HostAuth.key, keyId: () => 'key');
    final dana = await tester.withSharedVault([], personal: [key, withKey('web'), withKey('mail')]);
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, 'web');
    expect(find.textContaining('Also used by \u2068mail\u2069'), findsOneWidget);
    expect(find.text('Copied, and stays here too'), findsOneWidget);
    await tester.tapKey('copySecret-privateKey-key');
    expect(find.textContaining('Also used by'), findsNothing);
  });

  testWidgets('several hosts move together, and the selection ends', (tester) async {
    final dana = await tester.withSharedVault([], personal: [sampleHost('web'), sampleHost('mail'), sampleHost('db')]);
    await tester.showHosts(dana.vault);
    await tester.longPress(byKey('host-web'));
    await tester.pumpAndSettle();
    await tester.tapKey('host-mail');
    await tester.tapKey('moreSelected');
    await tester.tapKey('moveToVaultSelected');
    await tester.tapKey('confirmMove');
    expect(dana.vault.hosts.single.name, 'db');
    expect(dana.shared.hosts, hasLength(2));
    expect(byKey('selected-web'), findsNothing);
    expect(byKey('moreSelected'), findsNothing);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a group whose name is taken asks whether to merge', (tester) async {
    final dana = await tester.withSharedVault(
      [sampleHost('mail', group: 'servers')],
      personal: [
        const GroupEntry(id: 'group', name: 'servers', username: 'root'),
        sampleHost('web', group: 'servers').copyWith(username: ''),
      ],
    );
    await tester.showHosts(dana.vault);
    await moveGroupFromMenu(tester, 'servers');
    expect(find.textContaining('servers (2)'), findsOneWidget);
    await tester.tapKey('mergeGroup');
    await tester.tapKey('confirmMove');
    final web = dana.shared.hosts.singleWhere((host) => host.name == 'web');
    expect((web.group, web.username), ('servers', 'root'));
    expect([dana.vault.hosts, dana.vault.groups], everyElement(isEmpty));
    await tester.closeWorldOf(dana);
  });

  group('a group that is linked to a cloud account', () {
    late FakeClouds clouds;

    setUp(() => clouds = FakeClouds()..droplets.add(droplet(1, 'web', publicIp: '203.0.113.1')));

    Future<TeamDevice> withCloud(WidgetTester tester, {String? token, bool isShared = false}) async {
      const group = GroupEntry(id: 'group', name: 'cloud');
      final link = CloudLinkEntry(
        id: 'link',
        provider: CloudProvider.digitalOcean,
        groupId: 'group',
        hostIdSeed: 'link',
        credentials: {'token': token ?? clouds.token},
      );
      HostEntry made(int machine, {String group = 'cloud'}) => sampleHost('made-$machine', group: group).copyWith(
        cloud: () => CloudOrigin(
          linkId: 'link',
          provider: CloudProvider.digitalOcean,
          machine: '$machine',
          idSeed: 'link',
          name: 'made-$machine',
          address: '203.0.113.$machine',
        ),
      );
      final entries = [group, link, made(1), made(2, group: 'mine')];
      final dana = await tester.withSharedVault(isShared ? entries : [], personal: isShared ? const [] : entries);
      for (final vault in dana.vault.allVaults) {
        CloudRefresher.use(CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now));
      }
      await tester.showHosts(dana.vault);
      await moveGroupFromMenu(tester, (isShared ? dana.shared : dana.vault).refTo('cloud'));
      return dana;
    }

    testWidgets('moves with the account, and warns that the team gets its key', (tester) async {
      final dana = await withCloud(tester);
      expect(find.text('\u2068DigitalOcean (cloud)\u2069'), findsOneWidget);
      expect(byKey('cloudSharedKey'), findsOneWidget);
      expect(
        find.text(
          '\u2068DigitalOcean (cloud)\u2069: the cloud account moves, and will no longer update \u2068made-2\u2069.',
        ),
        findsOneWidget,
      );
      await tester.tapKey('confirmMove');
      expect(byKey('confirmMove'), findsNothing);
      expect(dana.shared.cloudLinks, hasLength(1));
      expect([for (final host in dana.vault.hosts) host.name], ['made-2']);
      await tester.closeWorldOf(dana);
    });

    testWidgets('moves out of a shared vault without that warning', (tester) async {
      await withCloud(tester, isShared: true);
      expect(find.text('\u2068DigitalOcean (cloud)\u2069'), findsOneWidget);
      expect(byKey('cloudSharedKey'), findsNothing);
      expect(mayConfirm(tester), isTrue);
    });

    testWidgets('closes the dialog when the vault that it leaves is gone', (tester) async {
      final dana = await withCloud(tester, isShared: true);
      dana.vault.showShared(const []);
      await tester.pumpAndSettle();
      expect(byKey('confirmMove'), findsNothing);
    });

    testWidgets('stays, with the name of the account, when the account cannot be read', (tester) async {
      final dana = await withCloud(tester, token: testSecret());
      await tester.tapKey('confirmMove');
      expect(byKey('moveNotice-cloudNotRead'), findsOneWidget);
      expect(find.textContaining('because \u2068DigitalOcean (cloud)\u2069 could not be read'), findsOneWidget);
      expect(mayConfirm(tester), isTrue);
      expect(dana.vault.cloudLinks, hasLength(1));
      expect([dana.shared.cloudLinks, dana.shared.hosts], everyElement(isEmpty));
      await tester.closeWorldOf(dana);
    });
  });

  testWidgets('without the server the dialog stays open and nothing moves', (tester) async {
    final dana = await tester.withSharedVault([], personal: [sampleHost('web')]);
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, 'web');
    dana.own.offline = true;
    await tester.tapKey('confirmMove');
    expect(byKey('moveNotice-notStarted'), findsOneWidget);
    expect((dana.vault.hosts.length, dana.shared.hosts.length), (1, 0));
    dana.own.offline = false;
    await tester.tapKey('confirmMove');
    expect((dana.vault.hosts.length, dana.shared.hosts.length), (0, 1));
    await tester.closeWorldOf(dana);
  });

  testWidgets('what changed meanwhile is shown, and asks to confirm again', (tester) async {
    final dana = await tester.withSharedVault([], personal: [sampleHost('web')]);
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, 'web');
    final second = await tester.outside(() async {
      await dana.sync();
      final second = await dana.world.secondDeviceOf(dana);
      await second.vault.put(second.vault.hosts.single.copyWith(name: 'web-1'));
      await second.sync();
      return second;
    });
    expect(second.vault.hosts, hasLength(1));
    await tester.tapKey('confirmMove');
    expect(byKey('moveNotice-changedMeanwhile'), findsOneWidget);
    expect(find.textContaining('web-1'), findsWidgets);
    await tester.tapKey('confirmMove');
    expect(dana.shared.hosts.single.name, 'web-1');
    await tester.closeWorldOf(dana);
  });

  testWidgets('a move that did not finish says that nothing was deleted, and only closes', (tester) async {
    final dana = await tester.withSharedVault([], personal: [sampleHost('web')]);
    await tester.showHosts(dana.vault);
    await moveFromMenu(tester, 'web');
    dana.world.server.before = (call) {
      if (call == 'POST vault records') dana.own.offline = true;
    };
    dana.world.server.losesAnswersOf.add('POST vault records');
    await tester.tapKey('confirmMove');
    expect(byKey('moveNotice-unfinished'), findsOneWidget);
    expect(byKey('confirmMove'), findsNothing);
    expect(dana.vault.hosts, hasLength(1));
    await tester.tapKey('closeMove');
    expect(byKey('closeMove'), findsNothing);
    await tester.closeWorldOf(dana);
  });

  testWidgets('databases with the same name are told apart by their host and user', (tester) async {
    DatabaseEntry on(String host) => DatabaseEntry(
      id: 'db-$host',
      hostId: host,
      kind: DatabaseKind.postgres,
      port: 5432,
      username: 'app',
      password: testSecret(),
      database: 'shop',
    );
    final dana = await tester.withSharedVault(
      [],
      personal: [
        const GroupEntry(id: 'group', name: 'servers'),
        sampleHost('web', group: 'servers'),
        sampleHost('mail', group: 'servers'),
        on('web'),
        on('mail'),
      ],
    );
    await tester.showHosts(dana.vault);
    await moveGroupFromMenu(tester, 'servers');
    expect(find.text('Password of \u2068app@web/shop (PostgreSQL 5432)\u2069', skipOffstage: false), findsOneWidget);
    expect(find.text('Password of \u2068app@mail/shop (PostgreSQL 5432)\u2069', skipOffstage: false), findsOneWidget);
  });

  testWidgets('an unfinished edit is asked about before the host moves', (tester) async {
    final dana = await tester.withSharedVault([], personal: [sampleHost('web')]);
    await tester.showHosts(dana.vault);
    await tester.tapKey('hostMenu-web');
    await tester.tapKey('hostEdit');
    await tester.type('host', '');
    await moveFromMenu(tester, 'web');
    await tester.tapKey('keepEditing');
    expect(byKey('confirmMove'), findsNothing);
    await moveFromMenu(tester, 'web');
    await tester.tapKey('discardDraft');
    expect(byKey('confirmMove'), findsOneWidget);
  });

  testWidgets('a reader is not offered a move', (tester) async {
    final web = sampleHost('web', group: 'servers');
    final noam = await tester.withSharedVault(
      [web],
      role: TeamRole.reader,
      personal: [sampleHost('own', group: 'mine')],
    );
    await tester.showHosts(noam.vault);
    await tester.tapKey('hostMenu-own');
    expect(byKey('hostMoveToVault'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.tapKey('groupMenu-mine');
    expect(byKey('groupMoveToVault'), findsNothing);
  });
}
