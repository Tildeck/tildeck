import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/cloud/cloud_round.dart';
import 'package:tildeck/teams/shared_team.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/vault/copy_between_vaults.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_clouds.dart';
import 'teams_support.dart';
import 'test_secrets.dart';

void main() {
  late TeamWorld world;
  late FakeClouds clouds;
  late TeamDevice dana, noam;

  const folder = GroupEntry(id: 'folder', name: 'Cloud');

  CloudLinkEntry link({String id = 'link', bool byItself = true, String? token}) => CloudLinkEntry(
    id: id,
    provider: CloudProvider.digitalOcean,
    groupId: folder.id,
    hostIdSeed: 'seed of $id',
    credentials: {'token': token ?? clouds.token},
    refreshOnStart: byItself,
  );

  void connect(TeamDevice device) {
    for (final vault in device.vault.allVaults) {
      CloudRefresher.use(CloudRefresher(vault, connect: clouds.connect, clock: () => clouds.now));
    }
  }

  CloudRefresher refresherOf(TeamDevice device) => CloudRefresher.of(device.shared);

  Future<void> round(TeamDevice device) => CloudRound(device.teams).run();

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  Future<void> syncAll() async {
    for (final device in [dana, noam, dana, noam]) {
      await device.sync();
    }
  }

  List<String> names(TeamDevice device) => [...device.hosts.values]..sort();

  Future<void> share(TeamRole role, {bool byItself = true}) async {
    await dana.createTeam();
    await dana.shared.putAll([folder, link(byItself: byItself)]);
    await dana.sync();
    await dana.add(noam, role);
    connect(dana);
    connect(noam);
  }

  setUp(() async {
    world = await TeamWorld.create();
    clouds = FakeClouds()..droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    dana = await world.person(danaId, 'dana');
    noam = await world.person(noamId, 'noam');
  });

  tearDown(() => world.close());

  test('an account linked by one member brings its machines to everyone, and another editor refreshes it', () async {
    await share(TeamRole.editor);
    expect(noam.shared.cloudLinks.single.credentials['token'] == clouds.token, isTrue);
    await refresherOf(dana).refresh(dana.shared.cloudLinks.single);
    await syncAll();
    expect(names(noam), ['web']);
    clouds.droplets.add(droplet(2, 'db', publicIp: '203.0.113.2'));
    final result = await refresherOf(noam).refresh(noam.shared.cloudLinks.single);
    await syncAll();
    expect(result!.added, 1);
    expect(names(dana), ['db', 'web']);
    expect(dana.shared.lastCloudRefresh('link')!.result.added, 1);
    expect(dana.vault.hosts, isEmpty);
  });

  test('two members who refresh at the same time get one host for a machine', () async {
    await share(TeamRole.editor);
    await Future.wait([
      for (final device in [dana, noam]) refresherOf(device).refresh(device.shared.cloudLinks.single),
    ]);
    await syncAll();
    for (final device in [dana, noam]) {
      expect(names(device), ['web']);
    }
  });

  test('a refresh by one member never undoes what another one edited', () async {
    await share(TeamRole.editor);
    await refresherOf(dana).refresh(dana.shared.cloudLinks.single);
    await syncAll();
    await noam.shared.put(noam.shared.hosts.single.copyWith(name: 'Shop', username: 'noam'));
    clouds.droplets[0] = droplet(1, 'web-1', publicIp: '203.0.113.9');
    await refresherOf(dana).refresh(dana.shared.cloudLinks.single);
    await syncAll();
    for (final device in [dana, noam]) {
      expect((names(device).single, device.shared.hosts.single.username), ('Shop', 'noam'));
    }
  });

  test('a reader has the link and never reads the cloud with it', () async {
    await share(TeamRole.reader);
    expect(noam.shared.cloudLinks, hasLength(1));
    await round(noam);
    expect(await refresherOf(noam).refresh(noam.shared.cloudLinks.single), isNull);
    expect(clouds.requests, isEmpty);
  });

  test('a member who becomes a reader stops reading at once, and nothing of it is kept', () async {
    await share(TeamRole.editor);
    clouds.answersWhen = Completer();
    final refreshing = refresherOf(noam).refresh(noam.shared.cloudLinks.single);
    await until(() => clouds.requests.isNotEmpty);
    noam.shared.role = TeamRole.reader;
    expect(await refreshing, isNull);
    clouds.answersWhen!.complete();
    await pumpEventQueue();
    expect((noam.shared.hosts.length, noam.shared.waitingChanges), (0, 0));
  });

  group('by itself', () {
    test('the vaults of a round are synced once, and every one that is due is refreshed', () async {
      await share(TeamRole.editor);
      await dana.vault.putAll([folder, link(id: 'own')]);
      await dana.sync();
      var syncs = 0;
      final refresh = dana.vault.refreshNow!;
      dana.vault.refreshNow = () {
        syncs++;
        return refresh();
      };
      await round(dana);
      expect(syncs, 1);
      expect((dana.vault.hosts.single.name, names(dana).single), ('web', 'web'));
    });

    test('it waits half an hour after a refresh on any device, and a link without its switch never starts', () async {
      await share(TeamRole.editor);
      await round(dana);
      await syncAll();
      final requests = clouds.requests.length;
      clouds.now = clouds.now.add(const Duration(minutes: 29));
      await round(noam);
      expect(clouds.requests, hasLength(requests));
      clouds.now = clouds.now.add(const Duration(minutes: 1));
      await round(noam);
      expect(clouds.requests, hasLength(requests + 1));
      await noam.shared.put(link(byItself: false));
      clouds.now = clouds.now.add(const Duration(hours: 1));
      await round(noam);
      expect(clouds.requests, hasLength(requests + 1));
    });

    test('a link whose group is gone is left alone', () async {
      await share(TeamRole.editor);
      await dana.shared.delete(folder.id);
      await round(dana);
      expect(clouds.requests, isEmpty);
    });

    for (final (why, prevent) in <(String, Future<void> Function())>[
      ('the server cannot be reached', () async => dana.own.offline = true),
      ('teams are turned off', () async => world.server.on = false),
      ('the user is signed out', () async => dana.vault.setAccount(null)),
    ]) {
      test('nothing starts when $why', () async {
        await share(TeamRole.editor);
        await prevent();
        await round(dana);
        expect(clouds.requests, isEmpty);
      });
    }

    test('nothing starts, and nothing read is kept, when the server was restored from a backup', () async {
      await share(TeamRole.editor);
      final backup = world.server.backup();
      await dana.teams.createSharedVault(dana.team.id, 'Staging');
      final shared = dana.team.vaults.values.firstWhere((vault) => vault.cloudLinks.isNotEmpty);
      clouds.answersWhen = Completer();
      final reading = round(dana);
      await until(() => clouds.requests.isNotEmpty);
      world.server.restore(backup);
      await dana.sync();
      expect(dana.team.problem, TeamProblem.serverWentBack);
      clouds.answersWhen!.complete();
      await reading;
      expect((shared.hosts.length, shared.lastCloudRefresh('link')), (0, null));
      clouds.now = clouds.now.add(const Duration(hours: 1));
      final requests = clouds.requests.length;
      await round(dana);
      expect(clouds.requests, hasLength(requests));
    });

    for (final (why, change) in <(String, Future<void> Function())>[
      (
        'another member turned it off and replaced the key',
        () async {
          final newKey = testSecret();
          await noam.shared.put(link(byItself: false, token: newKey));
          await noam.sync();
          await dana.sync();
          expect(dana.shared.cloudLinks.single.credentials['token'] == newKey, isTrue);
        },
      ),
      ('another member turned it off', () async => dana.shared.put(link(byItself: false))),
      ('the user signed out', () async => dana.vault.setAccount(null)),
    ]) {
      test('what is being read is not kept, and nothing else is read, once $why', () async {
        await share(TeamRole.editor);
        clouds.answersWhen = Completer();
        final reading = round(dana);
        await until(() => clouds.requests.isNotEmpty);
        await change();
        clouds.answersWhen!.complete();
        await reading;
        expect(clouds.requests, hasLength(1));
        expect((dana.shared.hosts.length, dana.shared.lastCloudRefresh('link')), (0, null));
      });
    }

    test('the personal vault goes on after signing out from a server that was restored', () async {
      await dana.vault.put(folder);
      await dana.sync();
      final earlier = (Map.of(dana.own.records), dana.own.revision);
      await dana.vault.put(link(id: 'own'));
      await dana.sync();
      dana.own
        ..records.clear()
        ..records.addAll(earlier.$1)
        ..revision = earlier.$2;
      final account = dana.vault.account;
      await dana.vault.setAccount(null);
      await dana.vault.setAccount(account);
      await dana.sync();
      expect(dana.vault.serverBehind, isNotEmpty);
      connect(dana);
      await round(dana);
      expect(clouds.requests, isEmpty);
      await dana.vault.setAccount(null);
      await round(dana);
      expect(dana.vault.hosts.single.name, 'web');
    });

    test('a vault that has a problem does not hold back another one', () async {
      await share(TeamRole.editor);
      final other = await dana.teams.createSharedVault(dana.team.id, 'Staging');
      final staging = dana.team.vaults[other]!;
      await staging.putAll([folder, link(id: 'staging')]);
      await dana.sync();
      connect(dana);
      final production = dana.team.vaults.values.firstWhere((vault) => vault != staging);
      await production.put(sharedHost('late'));
      world.server.refusesPushesTo[production.vaultId] = (status: 413, code: 'shared_vault_full');
      await round(dana);
      expect(dana.team.vaultProblems, {production.vaultId: SharedVaultProblem.full});
      expect((staging.hosts.length, production.lastCloudRefresh('link')), (1, null));
    });

    test('a push that the server refuses for the role does not count as synced', () async {
      await share(TeamRole.editor);
      await noam.shared.put(sharedHost('late'));
      world.server.refusesPushesTo[noam.shared.vaultId] = (status: 403, code: 'team_role_required');
      expect(await noam.vault.refreshNow!(), {noam.vault});
      world.server.refusesPushesTo.clear();
      expect(await noam.vault.refreshNow!(), {noam.vault, noam.shared});
    });

    test('it starts after an unlock, once the shared vaults are open', () async {
      await share(TeamRole.editor);
      await dana.engine.idle;
      final running = CloudRound(dana.teams)..start();
      addTearDown(running.stop);
      await until(() => dana.shared.lastCloudRefresh('link') != null);
      dana.vault.lock();
      clouds.now = clouds.now.add(const Duration(hours: 1));
      final requests = clouds.requests.length;
      await dana.unlock();
      await until(() => clouds.requests.length > requests);
      running.stop();
      await dana.sync();
    });
  });

  test('an account that one member unlinked does not come back from another who refreshes meanwhile', () async {
    await share(TeamRole.editor);
    await noam.shared.putAll(const [], deleting: ['link']);
    await refresherOf(dana).refresh(dana.shared.cloudLinks.single);
    await syncAll();
    for (final device in [dana, noam]) {
      expect(device.shared.cloudLinks, isEmpty);
    }
  });

  test('a copy of a host takes neither the link nor its key', () async {
    await share(TeamRole.editor);
    await refresherOf(dana).refresh(dana.shared.cloudLinks.single);
    final plan = CopyPlan.of(dana.shared, dana.shared.hosts);
    final copies = plan.copiesInto(dana.vault, {...plan.secrets}).entries;
    expect(copies.map((entry) => entry.type), [HostEntry.recordType]);
    expect((copies.single as HostEntry).cloud, isNull);
    expect(plan.leftOut.single.entry, isA<CloudLinkEntry>());
    expect(CopyPlan.of(dana.shared, [dana.shared.cloudLinks.single]).taken, isEmpty);
  });

  test('a new key of the vault keeps the link, and it is still there after a restart', () async {
    await share(TeamRole.editor);
    await dana.teams.removeMember(dana.team.id, noamId);
    expect(dana.shared.generation, 2);
    await dana.restart();
    expect(dana.shared.cloudLinks.single.credentials['token'] == clouds.token, isTrue);
    expect(dana.shared.status, VaultStatus.unlocked);
  });
}
