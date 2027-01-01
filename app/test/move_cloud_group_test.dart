import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/vault/folder_place.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/move_between_vaults.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_clouds.dart';
import 'teams_support.dart';

extension on Vault {
  CloudLinkEntry get link => cloudLinks.single;
  HostEntry hostNamed(String name) => hosts.singleWhere((host) => host.name == name);
  List<String> get hostNames => [for (final host in hosts) host.name]..sort();

  Future<CloudResult?> refreshes({bool bringBackDeleted = false}) =>
      CloudRefresher.of(this).refresh(link, bringBackDeleted: bringBackDeleted);
}

void main() {
  late TeamWorld world;
  late FakeClouds clouds;
  late TeamDevice dana;
  late Vault personal, shared;

  const folder = GroupEntry(id: 'folder', name: 'Cloud', username: 'root');

  CloudLinkEntry link({String id = 'link', List<String> formerSeeds = const []}) => CloudLinkEntry(
    id: id,
    provider: CloudProvider.digitalOcean,
    groupId: folder.id,
    hostIdSeed: 'seed of $id',
    formerSeeds: formerSeeds,
    credentials: {'token': clouds.token},
  );

  void connect(TeamDevice device) {
    for (final vault in device.vault.allVaults) {
      CloudRefresher.use(CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now));
    }
  }

  MovePlan planOf(Vault from, Vault target, {String path = 'Cloud', bool merges = false}) => MovePlan.of(
    from,
    target,
    const [],
    folder: merges ? FolderPlace.into(path, target) : FolderPlace.asNew(path, target),
  );

  Future<void> moves(Vault from, Vault target, {String path = 'Cloud', bool merges = false}) async =>
      expect(await planOf(from, target, path: path, merges: merges).carryOut(), MoveOutcome.moved);

  setUp(() async {
    world = await TeamWorld.create();
    clouds = FakeClouds()
      ..droplets.addAll([
        droplet(1, 'web', publicIp: '203.0.113.1'),
        droplet(2, 'db', publicIp: '203.0.113.2'),
        droplet(3, 'mail', publicIp: '203.0.113.3'),
      ]);
    dana = await world.person(danaId, 'dana');
    await dana.createTeam();
    personal = dana.vault;
    shared = dana.shared;
    connect(dana);
    await personal.putAll([folder, link()]);
    await personal.refreshes();
    await dana.sync();
  });

  tearDown(() => world.close());

  test('the account moves with its group and hosts, and goes on updating them there', () async {
    final refreshedAt = personal.lastCloudRefresh('link')!.at;
    await moves(personal, shared);
    expect([personal.cloudLinks, personal.hosts, personal.groups], everyElement(isEmpty));
    expect(personal.lastCloudRefresh('link'), isNull);
    expect(shared.link.credentials['token'] == clouds.token, isTrue);
    expect(shared.entry<GroupEntry>(shared.link.groupId)!.name, 'Cloud');
    expect(shared.lastCloudRefresh(shared.link.id)!.at, refreshedAt);
    expect(shared.hostNames, ['db', 'mail', 'web']);

    clouds.droplets[0] = droplet(1, 'web', publicIp: '203.0.113.9');
    final result = await shared.refreshes();
    expect((result!.added, result.updated, result.deletedByUser), (0, 1, 0));
    expect(shared.hostNamed('web').host, '203.0.113.9');
    expect(shared.hosts, hasLength(3));
  });

  test('another member gets the link, and a refresh there does not bring back what was deleted', () async {
    final noam = await world.person(noamId, 'noam');
    await dana.add(noam, TeamRole.editor);
    connect(noam);
    await personal.delete(personal.hostNamed('db').id);
    await dana.sync();
    await moves(personal, shared);
    await noam.sync();
    final result = await noam.shared.refreshes();
    expect((result!.added, result.deletedByUser), (0, 1));
    expect(noam.shared.hostNames, ['mail', 'web']);
  });

  test('a host that was deleted before the move comes back only when the user asks for it', () async {
    await personal.delete(personal.hostNamed('db').id);
    await dana.sync();
    await moves(personal, shared);
    expect((await shared.refreshes())!.deletedByUser, 1);
    expect(shared.hostNames, ['mail', 'web']);
    await shared.refreshes(bringBackDeleted: true);
    expect(shared.hostNames, ['db', 'mail', 'web']);
  });

  test('what was deleted before, between, and after two moves stays deleted', () async {
    await personal.delete(personal.hostNamed('db').id);
    await dana.sync();
    await moves(personal, shared);
    await shared.delete(shared.hostNamed('mail').id);
    await dana.sync();
    expect((await shared.refreshes())!.deletedByUser, 2);
    await dana.sync();
    await moves(shared, personal);
    expect((await personal.refreshes())!.deletedByUser, 2);
    expect(personal.hostNames, ['web']);
    await personal.delete(personal.hostNamed('web').id);
    expect((await personal.refreshes())!.deletedByUser, 3);
    expect(personal.hosts, isEmpty);
  });

  test('a host that the user kept without the link does not get a second one', () async {
    final web = personal.hostNamed('web');
    await personal.put(web.copyWith(cloud: () => null));
    await dana.sync();
    await moves(personal, shared);
    expect(shared.hostNamed('web').cloud, isNull);
    final result = await shared.refreshes();
    expect((result!.added, result.deletedByUser), (0, 0));
    expect(shared.hostNames, ['db', 'mail', 'web']);
  });

  test('a host in another group stays, and is not added in the other vault', () async {
    final web = personal.hostNamed('web');
    await personal.put(web.copyWith(group: 'Mine'));
    await dana.sync();
    final plan = planOf(personal, shared);
    expect([for (final host in plan.hostsStayingWithoutLink.values.single) host.name], ['web']);
    expect(await plan.carryOut(), MoveOutcome.moved);
    expect(personal.hostNames, ['web']);
    expect((await shared.refreshes())!.added, 0);
    expect(shared.hostNames, ['db', 'mail']);

    await moves(shared, personal);
    expect((await personal.refreshes())!.added, 0);
    expect(personal.hosts.where((host) => host.name == 'web').single.group, 'Mine');
  });

  test('of two hosts of one machine, the one that moves is updated and stays deleted afterwards', () async {
    final web = personal.hostNamed('web');
    await personal.put(VaultEntry.fromJson('second', web.type, {...web.dataJson(), 'name': 'zweb', 'group': 'Mine'}));
    await dana.sync();
    await moves(personal, shared);
    clouds.droplets[0] = droplet(1, 'web', publicIp: '203.0.113.9');
    expect((await shared.refreshes())!.added, 0);
    expect(shared.hostNamed('web').host, '203.0.113.9');
    await shared.delete(shared.hostNamed('web').id);
    final result = await shared.refreshes();
    expect((result!.added, result.deletedByUser), (0, 1));
    expect(shared.hostNames, ['db', 'mail']);
  });

  test('a host that an earlier link of the account left behind goes along with the new link', () async {
    final earlier = link();
    await personal.putAll(
      [link(id: 'later', formerSeeds: earlier.seeds)],
      deleting: ['link'],
    );
    await dana.sync();
    await moves(personal, shared);
    final result = await shared.refreshes();
    expect((result!.added, result.deletedByUser), (0, 0));
    expect(shared.hostNames, ['db', 'mail', 'web']);
    expect({for (final host in shared.hosts) host.cloud!.linkId}, {shared.link.id});
  });

  test('a host that an earlier link of another account left behind stays without a link', () async {
    await personal.putAll(
      [link(id: 'later', formerSeeds: link().seeds)],
      deleting: ['link'],
    );
    await dana.sync();
    clouds.droplets.removeWhere((machine) => machine['name'] == 'db');
    await moves(personal, shared);
    await shared.refreshes();
    expect(shared.hostNames, ['db', 'mail', 'web']);
    expect(shared.hostNamed('db').cloud, isNull);
  });

  test('a jump host in another group is copied without the account', () async {
    final web = personal.hostNamed('web'), db = personal.hostNamed('db');
    await personal.putAll([
      web.copyWith(jumpHostIds: [db.id]),
      db.copyWith(group: 'Mine'),
    ]);
    await dana.sync();
    await moves(personal, shared);
    expect(personal.hostNames, ['db']);
    final jump = shared.hostNamed('db');
    expect(jump.cloud, isNull);
    clouds.droplets[1] = droplet(2, 'db', publicIp: '203.0.113.9');
    expect((await shared.refreshes())!.deletedByUser, 1);
    expect(shared.entry<HostEntry>(jump.id)!.host, '203.0.113.2');
    expect(shared.hostNames, ['db', 'mail', 'web']);
  });

  test('a group above the linked one takes it along', () async {
    await personal.putAll([folder.renamed('Office/Cloud')]);
    await personal.refreshes();
    await dana.sync();
    await moves(personal, shared, path: 'Office');
    expect(shared.entry<GroupEntry>(shared.link.groupId)!.name, 'Office/Cloud');
    expect(personal.cloudLinks, isEmpty);
  });

  test('in a merge, the link belongs to the group that was there, or to a new one', () async {
    await shared.put(const GroupEntry(id: 'there', name: 'Cloud'));
    await dana.sync();
    await moves(personal, shared, merges: true);
    expect(shared.groups.single.id, 'there');
    expect(shared.link.groupId, 'there');
    expect((await shared.refreshes())!.added, 0);

    await dana.sync();
    final old = shared.hostNamed('web').copyWith(group: 'Cloud', cloud: () => null);
    await personal.put(HostEntry(id: 'old', name: 'old', group: 'Cloud', host: old.host, username: 'root'));
    await dana.sync();
    await moves(shared, personal, merges: true);
    expect(personal.entry<GroupEntry>(personal.link.groupId)!.name, 'Cloud');
    expect((await personal.refreshes())!.added, 0);
  });

  test('moving hosts alone leaves the account where it is', () async {
    final plan = MovePlan.of(personal, shared, [personal.hostNamed('web')]);
    expect(plan.links, isEmpty);
    expect(await plan.carryOut(), MoveOutcome.moved);
    expect(shared.cloudLinks, isEmpty);
    expect(shared.hosts.single.cloud, isNull);
    expect((await personal.refreshes())!.deletedByUser, 1);
  });

  group('nothing moves', () {
    Future<void> stays() async {
      final named = <CloudLinkEntry>[];
      expect(await planOf(personal, shared).carryOut(onNotRead: named.addAll), MoveOutcome.cloudNotRead);
      expect([for (final link in named) link.id], ['link']);
      expect([shared.cloudLinks, shared.hosts, shared.groups], everyElement(isEmpty));
      expect(personal.cloudLinks, hasLength(1));
    }

    test('when the provider does not take the key', () async {
      await personal.put(
        CloudLinkEntry.fromJson('link', {
          ...link().dataJson(),
          'credentials': {'token': clouds.tokenOfOtherAccount.split('').reversed.join()},
        })!,
      );
      await dana.sync();
      await stays();
    });

    test('when a part of the account cannot be read', () async {
      clouds
        ..ec2['eu-west-1'] = []
        ..regionsOff.add('eu-central-1');
      await personal.put(
        CloudLinkEntry(
          id: 'link',
          provider: CloudProvider.aws,
          groupId: folder.id,
          hostIdSeed: 'seed of link',
          credentials: clouds.awsCredentials,
          regions: const ['eu-west-1', 'eu-central-1'],
        ),
      );
      await dana.sync();
      await stays();
    });

    test('while the account is being refreshed', () async {
      final refresher = CloudRefresher.of(personal);
      final reading = refresher.list(personal.link);
      await stays();
      await reading;
    });
  });

  test('a host deleted while the account is read stops the move', () async {
    final plan = planOf(personal, shared);
    clouds.afterAnswer = () => personal.delete(personal.hostNamed('web').id).ignore();
    expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
    expect(shared.hosts, isEmpty);
  });
}
