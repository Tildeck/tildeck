import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/cloud_machine.dart';
import 'package:tildeck/cloud/cloud_merge.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/cloud/host_ids.dart';
import 'package:tildeck/vault/groups.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_clouds.dart';
import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  late FakeClouds clouds;
  late PersonalVault vault;
  late CloudRefresher refresher;

  CloudLinkEntry link({
    String id = 'link',
    CloudProvider provider = CloudProvider.digitalOcean,
    Set<CloudTagSource> tags = const {CloudTagSource.labels},
    CloudSubgroups subgroups = CloudSubgroups.none,
    CloudAddress address = CloudAddress.publicIp,
    bool userFromGroup = false,
    String onlyTagged = '',
    bool withStopped = true,
    bool refreshOnStart = false,
    List<String> formerSeeds = const [],
    List<String> regions = const [],
    String? token,
  }) => CloudLinkEntry(
    id: id,
    provider: provider,
    groupId: 'group',
    hostIdSeed: 'seed of $id',
    formerSeeds: formerSeeds,
    credentials: provider == CloudProvider.aws ? clouds.awsCredentials : {'token': token ?? clouds.token},
    tags: tags,
    subgroups: subgroups,
    subgroupTag: 'env',
    address: address,
    userFromGroup: userFromGroup,
    onlyTagged: onlyTagged,
    withStopped: withStopped,
    refreshOnStart: refreshOnStart,
    regions: regions,
  );

  setUp(() async {
    clouds = FakeClouds();
    vault = await newVault([const GroupEntry(id: 'group', name: 'Clouds/Work')]);
    refresher = CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now);
  });

  Future<CloudResult> refresh(CloudLinkEntry link, {bool bringBackDeleted = false}) async {
    await vault.put(link);
    return (await refresher.refresh(link, bringBackDeleted: bringBackDeleted))!;
  }

  HostEntry named(String name) => vault.hosts.singleWhere((h) => h.name == name);

  test('machines come into the group, each in the subgroup and with the tags that were chosen', () async {
    clouds.droplets.addAll([
      droplet(1, 'web', publicIp: '203.0.113.1', tags: ['env:prod/eu', 'web']),
      droplet(2, 'plain', publicIp: '203.0.113.2'),
      droplet(3, 'inside', privateIp: '10.0.0.3'),
    ]);
    final result = await refresh(link(tags: {...CloudTagSource.values}, subgroups: CloudSubgroups.tag));
    expect((result.added, result.withoutAddress, result.problems.length), (2, 1, 0));
    final web = named('web');
    expect((web.host, web.username, web.group), ('203.0.113.1', 'root', 'Clouds/Work/prod-eu'));
    expect(web.tags, ['env:prod/eu', 'web', 'fra1', 's-1vcpu-1gb']);
    expect(named('plain').group, 'Clouds/Work');
    final last = vault.lastCloudRefresh('link')!;
    expect((last.at, last.result.added), (clouds.now, 2));
  });

  test('a refresh changes what came from the cloud, and keeps every edit of the user', () async {
    clouds.droplets.addAll([
      droplet(1, 'web', publicIp: '203.0.113.1', tags: ['old', 'kept']),
      droplet(2, 'db', publicIp: '203.0.113.2', tags: ['old', 'unwanted']),
    ]);
    await refresh(link());
    final db = named('db');
    await vault.put(
      HostEntry.fromJson(db.id, {
        ...db.dataJson(),
        'name': 'Main database',
        'username': 'postgres',
        'notes': 'ask Dana',
        'group': 'Mine',
        'tags': ['old', 'important'],
      }),
    );
    clouds.droplets
      ..clear()
      ..addAll([
        droplet(1, 'web-1', publicIp: '203.0.113.11', tags: ['new', 'kept']),
        droplet(2, 'db-1', publicIp: '203.0.113.12', tags: ['new', 'unwanted']),
      ]);
    final result = await refresh(link());
    expect((result.added, result.updated), (0, 2));
    final web = named('web-1');
    expect([web.host, ...web.tags], ['203.0.113.11', 'kept', 'new']);
    final edited = named('Main database');
    expect((edited.id, edited.host, edited.username, edited.notes), (db.id, '203.0.113.12', 'postgres', 'ask Dana'));
    expect(edited.group, 'Mine');
    expect(edited.tags, ['important', 'new'], reason: 'a cloud tag the user took off stays off');
    expect((await refresh(link())).updated, 0);
  });

  test('a tag the user had first stays when the cloud drops the same tag', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link());
    await vault.put(named('web').copyWith(tags: ['mine']));
    for (final tags in [
      ['mine', 'theirs'],
      ['mine', 'theirs'],
      <String>[],
    ]) {
      clouds.droplets[0] = droplet(1, 'web', publicIp: '203.0.113.1', tags: tags);
      await refresh(link());
    }
    expect(named('web').tags, ['mine']);
  });

  test('names from the cloud lose what would change how they read', () async {
    clouds.droplets.add(droplet(1, 'web-\u202Edorp\n', publicIp: '203.0.113.1', tags: ['env:\u2066a\tb', '\u200F']));
    await refresh(link(subgroups: CloudSubgroups.tag));
    final host = vault.hosts.single;
    expect((host.name, host.tags.join(), host.group), ('web-dorp', 'env:a b', 'Clouds/Work/a b'));
  });

  test('an image that can no longer be read leaves the username as it is, and says why when it was refused', () async {
    final aws = link(provider: CloudProvider.aws, regions: ['eu-west-1']);
    clouds
      ..images['ami-1'] = 'ubuntu-noble-24.04'
      ..ec2['eu-west-1'] = [ec2Instance('i-1', name: 'web', publicIp: '203.0.113.1', image: 'ami-1')];
    await refresh(aws);
    expect(named('web').username, 'ubuntu');
    clouds.images.clear();
    final gone = await refresh(aws);
    expect((named('web').username, gone.updated, gone.problems.length), ('ubuntu', 0, 0));
    clouds.forbidden.add('DescribeImages');
    final refused = await refresh(aws);
    expect((named('web').username, refused.updated), ('ubuntu', 0));
    expect(refused.problems.single.kind, CloudProblemKind.imagesUnread);
    clouds.ec2['eu-west-1']!.clear();
    await refresh(aws);
    expect(vault.hosts.single.cloud!.absence, CloudAbsence.gone, reason: 'the machines themselves were read');
  });

  test('a refresh that read nothing marks nothing', () async {
    clouds.ec2['eu-west-1'] = [ec2Instance('i-1', name: 'web', publicIp: '203.0.113.1')];
    final aws = link(provider: CloudProvider.aws, regions: ['eu-west-1']);
    await refresh(aws);
    await refresher.apply(aws, const CloudListing(problems: [CloudProblem(CloudProblemKind.unexpected)]));
    expect(absentHosts(vault, aws), isEmpty);
  });

  test('a machine that is gone is marked and never deleted, and is no longer marked when it is back', () async {
    clouds.droplets.addAll([droplet(1, 'web', publicIp: '203.0.113.1'), droplet(2, 'db', publicIp: '203.0.113.2')]);
    await refresh(link());
    final gone = clouds.droplets.removeAt(1);
    await refresh(link());
    expect(vault.hosts, hasLength(2));
    expect(absentHosts(vault, link()).map((h) => (h.name, h.cloud!.absence)), [('db', CloudAbsence.gone)]);
    clouds.droplets.add(gone);
    await refresh(link());
    expect(absentHosts(vault, link()), isEmpty);
  });

  test('stopped machines and other tags stay out, and the hosts they had are offered for removal', () async {
    clouds.droplets.addAll([
      droplet(1, 'web', publicIp: '203.0.113.1', tags: ['env:prod']),
      droplet(2, 'off', publicIp: '203.0.113.2', status: 'off', tags: ['env:prod']),
      droplet(3, 'test', publicIp: '203.0.113.3', tags: ['env:test']),
    ]);
    expect((await refresh(link(onlyTagged: 'ENV=prod', withStopped: false))).added, 1);
    expect((await refresh(link(onlyTagged: 'env'))).added, 2);
    await refresh(link(onlyTagged: 'env:prod', withStopped: false));
    expect(absentHosts(vault, link()).map((h) => (h.name, h.cloud!.absence)), [
      ('off', CloudAbsence.leftOut),
      ('test', CloudAbsence.leftOut),
    ]);
  });

  test('a stopped machine that lost its address keeps the one it had', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link());
    clouds.droplets[0] = droplet(1, 'web', status: 'off');
    await refresh(link());
    expect(named('web').host, '203.0.113.1');
  });

  test('a host the user deleted stays deleted until asked for', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link());
    await vault.delete(named('web').id);
    expect((await refresh(link())).deletedByUser, 1);
    expect(vault.hosts, isEmpty);
    expect((await refresh(link(), bringBackDeleted: true)).added, 1);
    expect(named('web').host, '203.0.113.1');
  });

  test(
    'a region that could not be read changes nothing there, and one that is not chosen anymore is left out',
    () async {
      clouds.ec2.addAll({
        'eu-west-1': [ec2Instance('i-1', name: 'eu', publicIp: '203.0.113.1')],
        'us-east-1': [ec2Instance('i-2', name: 'us', publicIp: '203.0.113.2')],
      });
      CloudLinkEntry aws(List<String> regions) => link(provider: CloudProvider.aws, regions: regions);
      await refresh(aws(['eu-west-1', 'us-east-1']));
      clouds.regionsOff.add('us-east-1');
      final result = await refresh(aws(['eu-west-1', 'us-east-1']));
      expect(result.problems.single.kind, CloudProblemKind.regionOff);
      expect(absentHosts(vault, link()), isEmpty);
      await refresh(aws(['eu-west-1']));
      expect(absentHosts(vault, link()).single.cloud!.absence, CloudAbsence.leftOut);
    },
  );

  test('without the usernames of images, the sign-in comes from the group', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link());
    await refresh(link(userFromGroup: true));
    expect(named('web').username, isEmpty);
  });

  test('two devices that refresh apart make the same hosts, and another account makes others', () {
    expect(hostIdFor('seed', '1'), hostIdFor('seed', '1'));
    expect(hostIdFor('seed', '1'), isNot(hostIdFor('other seed', '1')));
    final syncId = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    expect(hostIdFor('seed', '1'), matches(syncId));
  });

  test('an account that is linked again takes the hosts it left, and leaves those of another account alone', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link());
    final other = CloudOrigin(
      linkId: 'gone',
      provider: CloudProvider.digitalOcean,
      machine: '77',
      name: 'x',
      address: 'x',
    );
    await vault.put(sampleHost('other').copyWith(cloud: () => other));
    await vault.delete('link');
    final again = link(id: 'again', formerSeeds: seedsLeftBehind(vault, CloudProvider.digitalOcean));
    final result = await refresh(again);
    expect((result.added, vault.hosts.length), (0, 2));
    expect(named('web').cloud!.linkId, 'again');
    expect(vault.entry<HostEntry>('other')!.cloud!.absence, isNull);
  });

  test('after joining a vault with the same account linked, a deleted machine stays deleted', () async {
    final password = testSecret();
    final account = await newVault([const GroupEntry(id: 'group', name: 'Clouds/Work')], password: password);
    final accountRefresher = CloudRefresher(account, connect: clouds.connect, clock: () => clouds.now);
    clouds.droplets.addAll([
      droplet(1, 'web', publicIp: '203.0.113.1'),
      droplet(2, 'db', publicIp: '203.0.113.2'),
      droplet(3, 'old', publicIp: '203.0.113.3'),
    ]);
    final accountLink = link(id: 'account-link');
    await account.put(accountLink);
    await accountRefresher.refresh(accountLink);
    await account.delete(account.hosts.singleWhere((h) => h.name == 'old').id);

    clouds.droplets.add(droplet(4, 'late', publicIp: '203.0.113.4'));
    await refresh(link());
    await vault.put(named('db').copyWith(name: 'My database'));
    await vault.put(
      PortForwardEntry(
        id: 'rule',
        name: 'Postgres',
        hostId: named('late').id,
        bindPort: 5432,
        destHost: 'localhost',
        destPort: 5432,
      ),
    );
    await joinAccount(vault, account, password);
    expect(vault.hosts.map((h) => h.name), ['db', 'late', 'My database', 'old', 'web']);
    expect(vault.forwards.single.hostId, named('late').id);
    expect(vault.hosts.map((h) => h.cloud!.linkId).toSet(), {'account-link'});

    Future<CloudResult> refreshAgain() async => (await refresher.refresh(vault.cloudLinks.single))!;
    expect((await refreshAgain()).added, 0);
    await vault.delete(named('late').id);
    expect((await refreshAgain()).deletedByUser, 1);
    await vault.putAll(const [], deleting: [for (final host in vault.hosts) host.id]);
    expect((await refreshAgain()).deletedByUser, 4);
    expect(vault.hosts, isEmpty);
  });

  test('a copy of a host is not the machine', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link());
    expect(named('web').copyWith(id: 'copy').cloud, isNull);
    expect(named('web').copyWith(name: 'renamed').cloud, isNotNull);
  });

  test('renaming the group keeps the link, and deleting it deletes the link with its key, with an undo', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(link(subgroups: CloudSubgroups.region));
    await moveGroup(vault, 'Clouds/Work', 'Servers');
    clouds.droplets.add(droplet(2, 'db', publicIp: '203.0.113.2'));
    await refresh(link(subgroups: CloudSubgroups.region));
    expect(vault.hosts.map((h) => h.group).toSet(), {'Servers/fra1'});
    final takeBack = await deleteGroupKeepingHosts(vault, 'Servers');
    expect((vault.cloudLinks.length, vault.hosts.length), (0, 2));
    await takeBack();
    expect(vault.cloudLinks, hasLength(1));
    await deleteGroupWithHosts(vault, 'Servers');
    expect([...vault.cloudLinks, ...vault.hosts], isEmpty);
  });

  test('only links that ask for it refresh by themselves, when the last refresh is half an hour old', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await vault.putAll([
      link(id: 'auto', refreshOnStart: true),
      link(id: 'manual'),
      link(id: 'recent', refreshOnStart: true),
      CloudRefreshEntry(id: 'last', linkId: 'recent', at: clouds.now, result: const CloudResult()),
    ]);
    await refresher.refreshDue();
    expect(
      [
        for (final id in ['auto', 'manual', 'recent']) vault.lastCloudRefresh(id)?.result.added,
      ],
      [1, null, 0],
    );
    Future<int> requestsAfter(Duration passed) async {
      clouds.now = clouds.now.add(passed);
      final before = clouds.requests.length;
      await refresher.refreshDue();
      return clouds.requests.length - before;
    }

    expect(await requestsAfter(const Duration(minutes: 29)), 0);
    clouds.droplets.single['networks'] = droplet(1, 'web', publicIp: '203.0.113.7')['networks'];
    expect(await requestsAfter(const Duration(minutes: 1)), 2);
    expect({for (final host in vault.hosts) host.host}, {'203.0.113.7'});
    expect(vault.lastCloudRefresh('manual'), isNull);
  });

  test('a refresh that started by itself and was stopped waits like one that ended, until the next unlock', () async {
    final password = testSecret();
    vault = await newVault([
      const GroupEntry(id: 'group', name: 'Work'),
      link(refreshOnStart: true),
    ], password: password);
    refresher = CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now)..start();
    addTearDown(refresher.stop);
    clouds.answersWhen = Completer();
    await pumpEventQueue();
    expect(refresher.isRunning('link'), isTrue);
    refresher.cancel('link');
    await pumpEventQueue();
    await refresher.refreshDue();
    expect((refresher.isRunning('link'), vault.lastCloudRefresh('link')), (false, null));

    clouds.answersWhen = null;
    vault.lock();
    await refresher.refreshDue();
    await vault.unlock(password);
    await pumpEventQueue();
    expect(vault.lastCloudRefresh('link'), isNotNull);
    await vault.flush();
  });

  testWidgets('it looks again every few minutes while it is running', (tester) async {
    var pulls = 0;
    final later = CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now)
      ..pullFirst = () async {
        pulls++;
        return false;
      };
    await tester.runAsync(() => vault.put(link(refreshOnStart: true)));
    later.start();
    await tester.pump(const Duration(minutes: 11));
    expect(pulls, 3);
    later.stop();
    await tester.pump(const Duration(hours: 1));
    expect(pulls, 3);
  });

  test(
    'at the start the vault is synced first, and without it nothing refreshes; the button refreshes anyway',
    () async {
      clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
      await vault.put(link(refreshOnStart: true));
      refresher.pullFirst = () async => false;
      await refresher.refreshDue();
      expect(clouds.requests, isEmpty);
      expect((await refresher.refresh(link()))!.added, 1);

      final other = CloudRefresher(
        vault,
        connect: clouds.connect,
        clock: () => clouds.now.add(const Duration(days: 1)),
      );
      final newToken = clouds.token;
      await vault.put(CloudLinkEntry.fromJson('link', {...link(refreshOnStart: true).dataJson(), 'credentials': {}})!);
      other.pullFirst = () async {
        await vault.put(
          CloudLinkEntry.fromJson('link', {
            ...link(refreshOnStart: true).dataJson(),
            'credentials': {'token': newToken},
          })!,
        );
        return true;
      };
      await other.refreshDue();
      expect(vault.lastCloudRefresh('link')!.result.problems, isEmpty, reason: 'it used the link as it came');
    },
  );

  test('locking the vault, or cancelling, stops a refresh and changes nothing', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await vault.put(link());
    for (final stop in [() => refresher.cancel('link'), vault.lock]) {
      clouds.answersWhen = Completer();
      final refreshing = refresher.refresh(link());
      stop();
      expect(await refreshing, isNull);
      expect(vault.hosts, isEmpty);
    }
  });

  Future<void> changeWhileReading(Future<void> Function() change, Future<Object?> Function() refreshing) async {
    clouds
      ..droplets.add(droplet(1, 'of the former account', publicIp: '203.0.113.1'))
      ..dropletsOfOtherAccount.add(droplet(7, 'of the new account', publicIp: '203.0.113.7'));
    clouds.answersWhen = Completer();
    final refreshed = refreshing();
    await pumpEventQueue();
    expect(clouds.requests, hasLength(1));
    await change();
    clouds.answersWhen!.complete();
    clouds.answersWhen = null;
    await refreshed;
  }

  for (final (how, start) in [
    ('that started by itself', () => refresher.refreshDue()),
    ('of the button', () => refresher.refresh(vault.cloudLinks.single)),
  ]) {
    test('a refresh $how whose account changes meanwhile reads the new account and none of the former', () async {
      await vault.put(link(refreshOnStart: true));
      await changeWhileReading(() => vault.put(link(token: clouds.tokenOfOtherAccount, refreshOnStart: true)), start);
      expect(vault.hosts.map((h) => h.name), ['of the new account']);
      expect(vault.lastCloudRefresh('link')!.result.added, 1);
    });

    test('a refresh $how whose account is deleted meanwhile leaves nothing', () async {
      await vault.put(link(refreshOnStart: true));
      await changeWhileReading(() => vault.delete('link'), start);
      expect((vault.hosts.length, clouds.requests.length, vault.lastCloudRefresh('link')), (0, 1, null));
    });
  }

  test('a refresh keeps what it read when only the way hosts are kept changes meanwhile', () async {
    await vault.put(link());
    await changeWhileReading(
      () => vault.put(link(tags: const {CloudTagSource.region})),
      () => refresher.refresh(vault.cloudLinks.single),
    );
    expect((vault.hosts.single.tags.join(), clouds.requests.length), ('fra1', 1));
  });

  test('a refresh reads the images as well when the user names of the hosts are wanted meanwhile', () async {
    CloudLinkEntry aws({required bool userFromGroup}) =>
        link(provider: CloudProvider.aws, regions: ['eu-west-1'], userFromGroup: userFromGroup);
    clouds
      ..images['ami-1'] = 'ubuntu-noble-24.04'
      ..ec2['eu-west-1'] = [ec2Instance('i-1', name: 'web', publicIp: '203.0.113.1', image: 'ami-1')];
    await vault.put(aws(userFromGroup: true));
    await changeWhileReading(
      () => vault.put(aws(userFromGroup: false)),
      () => refresher.refresh(vault.cloudLinks.single),
    );
    expect(named('web').username, 'ubuntu');
  });

  test('an entry of a provider this version does not know stays closed, not damaged', () {
    final link = VaultEntry.fromJson('x', CloudLinkEntry.recordType, {'provider': 'later', 'credentials': 'new kind'});
    expect(link, isA<UnknownEntry>());
    expect(link.dataJson(), {'provider': 'later', 'credentials': 'new kind'});
    final host = sampleHost('h').dataJson()..['cloud'] = {'provider': 'later', 'link_id': 'x', 'machine': '1'};
    expect(HostEntry.fromJson('h', host.cast<String, dynamic>()).cloud, isNull);
  });
}
