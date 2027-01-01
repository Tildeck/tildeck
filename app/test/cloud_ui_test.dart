import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_clouds.dart';
import 'hosts_support.dart';
import 'test_secrets.dart';

extension on WidgetTester {
  Future<void> wait() async {
    const savesInARow = 4;
    for (var save = 0; save < savesInARow; save++) {
      for (var i = 0; i < 15; i++) {
        await runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
        await pump(const Duration(milliseconds: 20));
      }
      await saved();
    }
  }

  Future<void> tapAndWait(String key) async {
    await ensureVisible(byKey(key).last);
    await pump(const Duration(milliseconds: 400));
    await tap(byKey(key).last);
    await wait();
  }
}

void main() {
  late FakeClouds clouds;

  setUp(() => clouds = FakeClouds());

  Future<PersonalVault> open(WidgetTester tester, List<VaultEntry> entries, {bool desktop = true}) async {
    final vault = await tester.vaultWith(entries);
    CloudRefresher.use(CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now));
    await tester.showHosts(vault, desktop: desktop);
    return vault;
  }

  Future<void> openProvider(WidgetTester tester, String provider, {bool desktop = true}) async {
    if (!desktop) await tester.tapAndWait('hostsMenu');
    await tester.tapAndWait('importHosts');
    await tester.tapAndWait('importCloud');
    await tester.tapAndWait('cloudProvider-$provider');
  }

  CloudLinkEntry linked() => CloudLinkEntry(
    id: 'link',
    provider: CloudProvider.digitalOcean,
    groupId: 'group',
    hostIdSeed: 'seed',
    credentials: {'token': clouds.token},
  );

  const group = GroupEntry(id: 'group', name: 'Cloud');

  testWidgets('an account is linked from the import dialog and its machines appear in the group', (tester) async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    final vault = await open(tester, const []);
    await openProvider(tester, 'digitalOcean');
    expect(find.textContaining('droplet:read'), findsOneWidget);
    await tester.tapAndWait('cloudSave');
    expect(find.text('This is needed to read the machines.'), findsOneWidget);
    expect(clouds.requests, isEmpty);

    await tester.type('cloud-token', clouds.token);
    await tester.tapAndWait('cloudSave');
    expect(byKey('cloudSave'), findsNothing);
    expect(vault.hosts.single.name, 'web');
    expect(vault.hosts.single.group, 'DigitalOcean');
    expect(vault.groups.single.name, 'DigitalOcean');
    expect(byKey('cloudLine-${vault.cloudLinks.single.id}'), findsOneWidget);
    expect(find.textContaining('1 added', findRichText: true), findsOneWidget);
    expect(find.textContaining(clouds.token), findsNothing);
  });

  testWidgets('a wrong key is explained in the form, and nothing is saved until the user says so', (tester) async {
    final vault = await open(tester, const [], desktop: false);
    await openProvider(tester, 'hetzner', desktop: false);
    await tester.type('cloud-token', testSecret());
    await tester.tapAndWait('cloudSave');
    expect(byKey('cloudFailure'), findsOneWidget);
    expect(find.textContaining('The provider refused the key'), findsOneWidget);
    expect(vault.cloudLinks, isEmpty);
    await tester.tapAndWait('cloudSaveOnly');
    expect(vault.lastCloudRefresh(vault.cloudLinks.single.id), isNull);
    expect(find.textContaining('Not refreshed yet', findRichText: true), findsOneWidget);
  });

  testWidgets('an account that could not be saved keeps its form open and says so', (tester) async {
    final vault = await open(tester, [group, linked()]);
    await tester.tapAndWait('cloudSettings-link');
    await tester.type('cloud-token', testSecret());
    await tester.tapAndWait('cloudSave');
    final full = (await tester.runAsync(
      () async => Directory('${(await vault.resolveFile()).path}.$pid.tmp').create(),
    ))!;
    await tester.tapAndWait('cloudSaveOnly');
    expect(byKey('saveFailure'), findsOneWidget);
    await tester.runAsync(full.delete);
    await tester.tapAndWait('cloudSaveOnly');
    expect(byKey('cloudSave'), findsNothing);
  });

  for (final discards in [false, true]) {
    final then = discards ? 'and goes back when it is discarded' : 'and is saved on the next try';
    testWidgets('a username of the group that could not be saved is still unsaved, $then', (tester) async {
      const old = GroupEntry(id: 'group', name: 'Cloud', username: 'old');
      final link = CloudLinkEntry(
        id: 'link',
        provider: CloudProvider.digitalOcean,
        groupId: 'group',
        hostIdSeed: 'seed',
        credentials: {'token': testSecret()},
        userFromGroup: true,
      );
      final password = testSecret();
      final vault = (await tester.runAsync(() => newVault([old, link], password: password)))!;
      CloudRefresher.use(CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now));
      await tester.showHosts(vault);
      await tester.tapAndWait('cloudSettings-link');
      await tester.type('cloudGroupUsername', 'new');
      await tester.tapAndWait('cloudSave');
      final full = (await tester.runAsync(
        () async => Directory('${(await vault.resolveFile()).path}.$pid.tmp').create(),
      ))!;
      await tester.tapAndWait('cloudSaveOnly');
      await tester.tapAndWait('cloudSaveOnly');
      expect(byKey('saveFailure'), findsOneWidget, reason: 'the second press did not save it either');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(byKey('discardDraft'), findsOneWidget);
      await tester.tapAndWait(discards ? 'discardDraft' : 'keepEditing');
      await tester.runAsync(full.delete);
      if (!discards) await tester.tapAndWait('cloudSaveOnly');
      expect(byKey('cloudSave'), findsNothing);
      expect(vault.groups.single.username, discards ? 'old' : 'new');
      await tester.runAsync(() async {
        await vault.flush();
        vault.lock();
        await vault.load();
        await vault.unlock(password);
      });
      expect(vault.groups.single.username, discards ? 'old' : 'new');
    });
  }

  testWidgets('AWS needs a region and a service, and a typed region counts', (tester) async {
    clouds.ec2['eu-west-1'] = [ec2Instance('i-1', name: 'api', publicIp: '203.0.113.9')];
    final vault = await open(tester, const []);
    await openProvider(tester, 'aws');
    await tester.type('cloud-access_key_id', clouds.awsKey.id);
    await tester.type('cloud-secret_access_key', clouds.awsKey.secret);
    await tester.type('cloud-session_token', clouds.awsKey.sessionToken);
    await tester.tapAndWait('cloudSave');
    expect(find.text('Choose at least one region.'), findsOneWidget);
    await tester.type('cloudRegion', 'ireland');
    expect(find.text('This is not a region name. It looks like eu-west-1.'), findsOneWidget);
    await tester.type('cloudRegion', 'eu-west-1');
    await tester.tapAndWait('cloudSave');
    expect(vault.cloudLinks.single.regions.join(), 'eu-west-1');
    expect(vault.hosts.single.name, 'api');
  });

  testWidgets('editing never shows the saved secret, keeps it when left empty, and replaces it when typed', (
    tester,
  ) async {
    final vault = await open(tester, [group, linked()]);
    await tester.tapAndWait('cloudSettings-link');
    expect(
      tester
          .widget<TextField>(find.descendant(of: byKey('cloud-token'), matching: find.byType(TextField)))
          .controller!
          .text,
      isEmpty,
    );
    expect(find.text('Saved. Leave empty to keep it.'), findsOneWidget);
    await tester.type('cloudOnlyTagged', 'env=prod');
    await tester.tapAndWait('cloudSave');
    expect(vault.cloudLinks.single.onlyTagged, 'env=prod');
    expect(vault.cloudLinks.single.credentials['token'] == clouds.token, isTrue);

    await tester.tapAndWait('cloudSettings-link');
    final other = testSecret();
    await tester.type('cloud-token', other);
    await tester.tapAndWait('cloudSave');
    await tester.tapAndWait('cloudSaveOnly');
    expect(vault.cloudLinks.single.credentials['token'] == other, isTrue);
  });

  testWidgets('the username can come from the group, which is saved with it', (tester) async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    final vault = await open(tester, [group, linked()]);
    await tester.tapAndWait('cloudSettings-link');
    await tester.choose('cloudUsername', 'One for the whole group');
    await tester.ensureVisible(byKey('cloudGroupUsername'));
    await tester.type('cloudGroupUsername', 'deploy');
    await tester.tapAndWait('cloudSave');
    expect(vault.groups.single.username, 'deploy');
    expect(vault.hosts.single.username, isEmpty);
    expect(find.text('deploy@${vault.hosts.single.host}'), findsOneWidget);
  });

  testWidgets('the username of a group is changed only by typing one', (tester) async {
    final link = CloudLinkEntry(
      id: 'link',
      provider: CloudProvider.digitalOcean,
      groupId: 'group',
      hostIdSeed: 'seed',
      credentials: {'token': clouds.token},
      userFromGroup: true,
    );
    final vault = await open(tester, [group, link, const GroupEntry(id: 'other', name: 'Shop', username: 'shop')]);
    await tester.tapAndWait('cloudSettings-link');
    await tester.runAsync(() => vault.put(group.withUsername('ops')));
    await tester.pumpAndSettle();
    await tester.type('cloud-token', clouds.token);
    await tester.tapAndWait('cloudSave');
    expect(vault.entry<GroupEntry>('group')!.username, 'ops');
    await openProvider(tester, 'digitalOcean');
    await tester.type('cloud-token', clouds.token);
    await tester.type('cloudGroup', 'Shop');
    await tester.choose('cloudUsername', 'One for the whole group');
    expect(
      tester
          .widget<TextField>(find.descendant(of: byKey('cloudGroupUsername'), matching: find.byType(TextField)))
          .controller!
          .text,
      'shop',
    );
    await tester.tapAndWait('cloudSave');
    expect(vault.cloudLinks, hasLength(2));
    expect(vault.entry<GroupEntry>('other')!.username, 'shop');
    await openProvider(tester, 'digitalOcean');
    await tester.type('cloud-token', clouds.token);
    await tester.choose('cloudUsername', 'One for the whole group');
    await tester.type('cloudGroupUsername', 'deploy');
    await tester.type('cloudGroup', 'Shop');
    await tester.type('cloudGroupUsername', '');
    await tester.tapAndWait('cloudSave');
    expect(vault.cloudLinks, hasLength(3));
    expect(vault.entry<GroupEntry>('other')!.username, isNull);
  });

  testWidgets('leaving a form with something typed asks first', (tester) async {
    final vault = await open(tester, const []);
    await openProvider(tester, 'digitalOcean');
    await tester.type('cloud-token', clouds.token);
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    await tester.tapAndWait('discardDraft');
    expect(byKey('cloudSave'), findsNothing);
    expect(vault.cloudLinks, isEmpty);
  });

  testWidgets('a slow provider can be cancelled in the form', (tester) async {
    clouds.answersWhen = Completer<void>();
    final vault = await open(tester, const []);
    await openProvider(tester, 'digitalOcean');
    await tester.type('cloud-token', clouds.token);
    await tester.tap(byKey('cloudSave'));
    await tester.pump();
    expect(byKey('cloudReading'), findsOneWidget);
    await tester.tapAndWait('cloudCancel');
    expect(byKey('cloudSave'), findsOneWidget);
    expect(vault.cloudLinks, isEmpty);
    clouds.answersWhen!.complete();
    await tester.pump();
  });

  testWidgets('machines that are gone are marked, and removed or kept only when the user chooses', (tester) async {
    clouds.droplets.addAll([
      droplet(1, 'web', publicIp: '203.0.113.1'),
      droplet(2, 'db', publicIp: '203.0.113.2'),
      droplet(3, 'old', publicIp: '203.0.113.3'),
    ]);
    final vault = await open(tester, [group, linked()]);
    await tester.tapAndWait('cloudRefresh-link');
    clouds.droplets.removeRange(1, 3);
    await tester.tapAndWait('cloudRefresh-link');
    HostEntry named(String name) => vault.hosts.singleWhere((h) => h.name == name);
    expect(vault.hosts, hasLength(3));
    expect(byKey('absent-${named('db').id}'), findsOneWidget);
    expect(find.text('2 machines were not in the last refresh.'), findsOneWidget);

    await tester.tapAndWait('cloudReview-link');
    await tester.tapAndWait('cloudAbsent-${named('old').id}');
    await tester.tapAndWait('cloudRemove');
    expect(vault.hosts.map((h) => h.name).toSet(), {'web', 'old'});

    await tester.tapAndWait('cloudReview-link');
    final old = named('old');
    await tester.runAsync(() => vault.put(HostEntry.fromJson(old.id, {...old.dataJson(), 'notes': 'rack 4'})));
    await tester.tapAndWait('cloudKeep');
    expect((named('old').cloud, named('old').notes), (null, 'rack 4'));
    expect(byKey('cloudReview-link'), findsNothing);
    await tester.tapAndWait('cloudRefresh-link');
    expect(vault.hosts.map((h) => h.name).toSet(), {'web', 'old'});
  });

  testWidgets('a deleted host stays deleted, and can be brought back', (tester) async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    final vault = await open(tester, [group, linked()]);
    await tester.tapAndWait('cloudRefresh-link');
    await tester.runAsync(() => vault.delete(vault.hosts.single.id));
    await tester.tapAndWait('cloudRefresh-link');
    expect(vault.hosts, isEmpty);
    await tester.tapAndWait('cloudBringBack-link');
    expect(vault.hosts.single.name, 'web');
    expect(byKey('cloudBringBack-link'), findsNothing);
  });

  testWidgets('unlinking keeps the hosts, removes the key, and can be undone', (tester) async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    final vault = await open(tester, [group, linked()]);
    await tester.tapAndWait('cloudRefresh-link');
    await tester.tapAndWait('cloudSettings-link');
    await tester.tapAndWait('cloudUnlink');
    expect(vault.cloudLinks, isEmpty);
    expect(vault.hosts, hasLength(1));
    await tester.tap(find.text('Undo'));
    await tester.wait();
    expect(vault.cloudLinks, hasLength(1));
  });

  testWidgets('an account that is linked again takes its hosts, and leaves what the user deleted or kept', (
    tester,
  ) async {
    clouds.droplets.addAll([
      for (final (i, name) in ['web', 'db', 'old', 'spare'].indexed) droplet(i + 1, name, publicIp: '203.0.113.$i'),
    ]);
    final vault = await open(tester, [group, linked()]);
    HostEntry named(String name) => vault.hosts.singleWhere((h) => h.name == name);
    await tester.tapAndWait('cloudRefresh-link');
    await tester.runAsync(() => vault.delete(named('old').id));
    await tester.tapAndWait('cloudSettings-link');
    await tester.tapAndWait('cloudUnlink');
    await openProvider(tester, 'digitalOcean');
    await tester.type('cloud-token', clouds.token);
    await tester.tapAndWait('cloudSave');
    expect(vault.hosts.map((h) => h.name), ['db', 'spare', 'web']);
    final again = vault.cloudLinks.single.id;
    expect(vault.hosts.map((h) => h.cloud!.linkId).toSet(), {again});

    await tester.runAsync(() async {
      await vault.delete(named('web').id);
      await vault.put(named('db').copyWith(cloud: () => null));
      await CloudRefresher.of(vault).refresh(vault.cloudLinks.single);
    });
    expect(vault.hosts.map((h) => h.name), ['db', 'spare']);
  });

  testWidgets('a problem of the last refresh is shown on the group', (tester) async {
    await open(tester, [
      group,
      linked(),
      CloudRefreshEntry(
        id: 'last',
        linkId: 'link',
        at: clouds.now,
        result: const CloudResult(
          withoutAddress: 2,
          problems: [CloudProblem(CloudProblemKind.regionOff, scope: 'EC2 il-central-1', code: 'AuthFailure')],
        ),
      ),
    ]);
    expect(find.textContaining('This region is off for the account'), findsOneWidget);
    expect(find.textContaining('2 machines have no address of the chosen kind'), findsOneWidget);
  });

  testWidgets('a link refreshes by itself only when the user turned it on', (tester) async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    final quiet = await open(tester, [group, linked()]);
    expect(quiet.hosts, isEmpty);
    expect(clouds.requests, isEmpty);
    final eager = await tester.vaultWith([
      group,
      VaultEntry.fromJson('link', CloudLinkEntry.recordType, {...linked().dataJson(), 'refresh_on_start': true}),
    ]);
    CloudRefresher.use(CloudRefresher(eager, connect: clouds.connect, clock: () => clouds.now));
    await tester.pumpWidget(const SizedBox());
    await tester.showHosts(eager);
    CloudRefresher.of(eager).refreshDue(isInOrder: () => true).ignore();
    await tester.wait();
    expect(eager.hosts.single.name, 'web');
  });
}
