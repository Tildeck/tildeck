import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/ui/cloud_link_page.dart';
import 'package:tildeck/ui/kept_entries_page.dart';
import 'package:tildeck/ui/team_page.dart';
import 'package:tildeck/ui/team_people.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_clouds.dart';
import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'waits.dart';

final t = lookupAppLocalizations(const Locale('en'));

void main() {
  late FakeClouds clouds;

  setUp(() => clouds = FakeClouds()..droplets.add(droplet(1, 'web', publicIp: '203.0.113.1')));

  const folder = GroupEntry(id: 'folder', name: 'Cloud');

  CloudLinkEntry link(String id) => CloudLinkEntry(
    id: id,
    provider: CloudProvider.digitalOcean,
    groupId: folder.id,
    hostIdSeed: 'seed of $id',
    credentials: {'token': clouds.token},
  );

  Future<TeamDevice> share(
    WidgetTester tester,
    List<VaultEntry> entries, {
    TeamRole role = TeamRole.manager,
    List<VaultEntry> personal = const [],
  }) async {
    final device = await tester.withSharedVault(entries, role: role, personal: personal);
    for (final vault in device.vault.allVaults) {
      CloudRefresher.use(CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now));
    }
    return device;
  }

  Future<void> press(WidgetTester tester, String key) async {
    await tester.ensureVisible(byKey(key).last);
    await tester.pumpAndSettle();
    await tester.tapKey(key);
  }

  for (final desktop in [true, false]) {
    final where = desktop ? 'desktop' : 'phone';

    testWidgets('an account is linked from a shared vault that is shown alone, on a $where', (tester) async {
      final dana = await share(tester, const []);
      await tester.showHosts(dana.vault, desktop: desktop);
      await press(tester, 'showVault-${dana.shared.vaultId}');
      expect(byKey('linkFirstCloud'), findsOneWidget);
      if (!desktop) await tester.tapKey('hostsMenu');
      expect(byKey('importHosts'), findsNothing);
      await tester.tapKey('linkCloud');
      await press(tester, 'cloudProvider-digitalOcean');
      expect(find.descendant(of: byKey('chooseVault'), matching: find.text('Production')), findsOneWidget);
      expect(byKey('cloudSharedKey'), findsOneWidget);
      await tester.type('cloud-token', clouds.token);
      expect(byKey('chooseVault'), findsNothing);
      await press(tester, 'cloudSave');
      await tester.until(() => dana.shared.hosts.isNotEmpty, 'the machines');
      await tester.saved();
      expect((dana.shared.hosts.single.name, dana.shared.cloudLinks.length), ('web', 1));
      expect((dana.vault.hosts.length, dana.vault.cloudLinks.length), (0, 0));
      expect(byKey('cloudRefresh-${dana.shared.cloudLinks.single.id}'), findsOneWidget);
      await tester.closeWorldOf(dana);
    });
  }

  testWidgets('from the import, the personal vault is chosen first, and the warning comes with a shared one', (
    tester,
  ) async {
    final dana = await share(tester, const []);
    await tester.showHosts(dana.vault);
    await tester.tapKey('importHosts');
    await press(tester, 'importCloud');
    await press(tester, 'cloudProvider-hetzner');
    expect(find.descendant(of: byKey('chooseVault'), matching: find.text(t.personalVault)), findsOneWidget);
    expect(byKey('cloudSharedKey'), findsNothing);
    await tester.choose('chooseVault', 'Production');
    expect(find.text('Hetzner Cloud'), findsWidgets);
    expect(byKey('cloudSharedKey'), findsOneWidget);
    await tester.closeWorldOf(dana);
  });

  testWidgets('the page lists the accounts of every vault, follows them, and opens each in its own', (tester) async {
    final dana = await share(tester, [folder, link('shared')], personal: [folder, link('own')]);
    await tester.showHosts(dana.vault);
    await tester.tapKey('importHosts');
    await press(tester, 'importCloud');
    Finder badgeOn(String id) =>
        find.descendant(of: byKey('cloudLink-$id'), matching: byKey('vaultBadge-${dana.shared.vaultId}'));
    expect((badgeOn('shared').evaluate().length, badgeOn('own').evaluate().length), (1, 0));
    await tester.runAsync(() => dana.vault.delete('own'));
    await tester.saved();
    expect(byKey('cloudLink-own'), findsNothing);
    await press(tester, 'cloudLink-shared');
    expect(find.descendant(of: byKey('vaultOfEntry'), matching: find.text('Production')), findsOneWidget);
    expect(byKey('cloudSharedKey'), findsNothing);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a reader sees the account and its problems, and can change nothing', (tester) async {
    final noam = await share(tester, [
      folder,
      link('link'),
      CloudRefreshEntry(
        id: 'last',
        linkId: 'link',
        at: clouds.now,
        result: const CloudResult(deletedByUser: 1, problems: [CloudProblem(CloudProblemKind.wrongKey)]),
      ),
    ], role: TeamRole.reader);
    await tester.showHosts(noam.vault);
    await tester.tapKey('showVault-${noam.shared.vaultId}');
    expect(byKey('linkCloud'), findsNothing);
    expect(byKey('cloudLine-link'), findsOneWidget);
    expect(find.textContaining(t.cloudProblemWrongKey), findsOneWidget);
    for (final button in ['cloudRefresh', 'cloudSettings', 'cloudBringBack']) {
      expect(byKey('$button-link'), findsNothing);
    }
    await tester.closeWorldOf(noam);
  });

  testWidgets('the settings of an account close when the user becomes a reader', (tester) async {
    final noam = await share(tester, [folder, link('link')], role: TeamRole.editor);
    await tester.showHosts(noam.vault);
    await tester.tapKey('cloudSettings-link');
    expect(byKey('cloudSave'), findsOneWidget);
    noam.shared.role = TeamRole.reader;
    await tester.pumpAndSettle();
    expect(byKey('cloudSave'), findsNothing);
    await tester.closeWorldOf(noam);
  });

  testWidgets('removing a person names the accounts whose key to replace, and making them a reader does not', (
    tester,
  ) async {
    final world = await tester.teamWorld();
    final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
    await tester.outside(() async {
      await dana.createTeam();
      await dana.shared.putAll([folder, link('link')]);
      await dana.sync();
      await dana.add(noam, TeamRole.editor);
    });
    tester.window(desktopWindow);
    await tester.pumpWidget(localized(TeamPage(teams: dana.teams, teamId: dana.team.id)));
    await tester.pumpAndSettle();
    await press(tester, 'person-$noamId');
    await press(tester, 'roleIn-${dana.shared.vaultId}');
    await tester.choose('role', t.teamRoleReader);
    expect(byKey('lostAccess'), findsOneWidget);
    expect(byKey('cloudsToChange'), findsNothing);
    await tester.choose('role', t.teamRoleNone);
    expect(find.text(t.teamCloudsToChange(1)), findsOneWidget);
    await press(tester, 'teamConfirm');
    await tester.until(() => byKey('accessEnded').evaluate().isNotEmpty, 'the new key');
    expect(find.text(t.teamChangeCloudKeys), findsOneWidget);
    expect(find.text(t.teamChangeNow), findsNothing);
    expect(find.text('DigitalOcean'), findsOneWidget);
    await tester.closeWorldOf(dana);
  });

  testWidgets('an account linked elsewhere meanwhile is named once the person is removed', (tester) async {
    final world = await tester.teamWorld();
    final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
    await tester.outside(() async {
      await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      await noam.shared.putAll([folder, link('link')]);
      await noam.sync();
    });
    expect(dana.shared.cloudLinks, isEmpty);
    tester.window(desktopWindow);
    await tester.pumpWidget(localized(TeamPage(teams: dana.teams, teamId: dana.team.id)));
    await tester.pumpAndSettle();
    await press(tester, 'person-$noamId');
    await press(tester, 'roleIn-${dana.shared.vaultId}');
    await tester.choose('role', t.teamRoleNone);
    expect(byKey('cloudsToChange'), findsNothing);
    await press(tester, 'teamConfirm');
    await tester.until(() => byKey('accessEnded').evaluate().isNotEmpty, 'the new key');
    expect(find.text(t.teamChangeCloudKeys), findsOneWidget);
    expect(find.text('DigitalOcean'), findsOneWidget);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a vault given while the question was open, and one done before a retry, are both counted', (
    tester,
  ) async {
    final world = await tester.teamWorld();
    final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
    late String staging;
    await tester.outside(() async {
      await dana.createTeam();
      await dana.shared.putAll([folder, link('first')]);
      await dana.add(noam, TeamRole.editor);
      staging = await dana.teams.createSharedVault(dana.team.id, 'Staging');
      await dana.team.vaults[staging]!.putAll([folder, link('link')]);
      await dana.sync();
    });
    tester.window(desktopWindow);
    late BuildContext inside;
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: Builder(
            builder: (context) {
              inside = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    removePerson(inside, dana.teams, dana.team, noamId).ignore();
    await tester.pumpAndSettle();
    await tester.outside(() => dana.teams.setRole(dana.team.id, staging, noamId, TeamRole.editor));
    var newKeys = 0;
    world.server.before = (call) {
      if (call == 'PUT vault key' && ++newKeys == 2) throw http.ClientException('no network');
    };
    await press(tester, 'teamConfirm');
    await tester.until(() => find.text(t.teamErrorUnanswered).evaluate().isNotEmpty, 'the answer that is missing');
    expect(byKey('accessEnded'), findsNothing);
    await press(tester, 'teamConfirm');
    await tester.until(() => byKey('accessEnded').evaluate().isNotEmpty, 'the new keys');
    expect(newKeys, 3);
    expect(find.text('DigitalOcean'), findsNWidgets(2));
    expect(byKey('vaultBadge-$staging'), findsOneWidget);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a machine that came back while its removal was being decided is not removed', (tester) async {
    final dana = await share(tester, [folder, link('link')]);
    final cloudLink = dana.shared.cloudLinks.single;
    Future<void> refresh() => tester.outside(() => CloudRefresher.of(dana.shared).refresh(cloudLink));
    await refresh();
    final back = [...clouds.droplets];
    clouds.droplets.clear();
    await refresh();
    await tester.showHosts(dana.vault);
    await tester.tapKey('showVault-${dana.shared.vaultId}');
    await press(tester, 'cloudReview-link');
    clouds.droplets.addAll(back);
    await refresh();
    await tester.tapKey('cloudRemove');
    expect(find.byType(AlertDialog), findsNothing);
    expect(dana.shared.hosts.single.name, 'web');
    await tester.closeWorldOf(dana);
  });

  for (final (what, lose) in <(String, Future<void> Function(TeamDevice))>[
    ('role', (noam) async => noam.shared.role = TeamRole.reader),
    ('access', (noam) => noam.shared.deleteFromDevice()),
  ]) {
    testWidgets('a vault whose $what was lost while the list was open opens no form', (tester) async {
      final noam = await share(tester, const [], role: TeamRole.editor);
      late BuildContext inside;
      await tester.pumpWidget(
        localized(
          Builder(
            builder: (context) {
              inside = context;
              return const SizedBox();
            },
          ),
        ),
      );
      final shared = noam.shared;
      await tester.runAsync(() => lose(noam));
      await showCloudLink(inside, shared, provider: CloudProvider.hetzner);
      await tester.pumpAndSettle();
      expect(find.byType(CloudLinkPage), findsNothing);
      await tester.closeWorldOf(noam);
    });
  }

  testWidgets('an account that waits for a decision after a restore is named', (tester) async {
    final world = await tester.teamWorld();
    final dana = await tester.personIn(world, danaId, 'dana');
    await tester.outside(() async {
      final id = await dana.createTeam();
      final backup = world.server.backup();
      await dana.shared.putAll([folder, link('link')]);
      await dana.sync();
      world.server.restore(backup);
      await dana.sync();
      await dana.teams.goOnAfterRestore(id, (await dana.teams.readRestoredTeam(id))!);
    });
    tester.window(desktopWindow);
    late BuildContext inside;
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: Builder(
            builder: (context) {
              inside = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    showKeptEntries(inside, dana.teams, dana.shared).ignore();
    await tester.pumpAndSettle();
    expect(find.descendant(of: byKey('kept-link'), matching: find.textContaining('DigitalOcean')), findsWidgets);
    expect(find.textContaining('Cloud'), findsWidgets);
    await tester.closeWorldOf(dana);
  });
}
