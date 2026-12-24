import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_clouds.dart';
import 'fake_sync_server.dart';
import 'sync_test.dart' hide main;
import 'test_secrets.dart';

void main() {
  late FakeClouds clouds;
  late Device a, b;

  CloudRefresher refresherOf(Device device) =>
      CloudRefresher(device.vault, connect: clouds.connect, clock: device.clock.call);

  Future<void> refresh(Device device) =>
      refresherOf(device).refresh(device.vault.entry<CloudLinkEntry>(device.vault.cloudLinks.single.id)!);

  Future<void> syncBoth() async {
    for (final device in [a, b, a, b]) {
      await device.sync();
    }
  }

  CloudLinkEntry linkWith(String id, String groupId, String token) => CloudLinkEntry(
    id: id,
    provider: CloudProvider.digitalOcean,
    groupId: groupId,
    hostIdSeed: testSecret(),
    credentials: {'token': token},
    refreshOnStart: true,
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-cloud-sync');
    server = FakeSyncServer();
    clouds = FakeClouds();
    a = await firstDevice();
    final groupId = a.vault.newId();
    await a.vault.putAll([GroupEntry(id: groupId, name: 'Cloud'), linkWith(a.vault.newId(), groupId, clouds.token)]);
    await a.sync();
    b = await secondDevice(a);
    await b.sync();
  });

  tearDown(() async {
    for (final device in devices) {
      await device.engine.idle;
      await device.vault.flush();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });

  HostEntry only(Device device) => device.vault.hosts.single;

  Future<void> editOn(Device device) async {
    device.clock.tick();
    await device.vault.put(
      HostEntry.fromJson(only(device).id, {
        ...only(device).dataJson(),
        'name': 'My web',
        'username': 'deploy',
        'notes': 'ask Dana',
      }),
    );
  }

  (String, String, String, String) shown(Device device) =>
      (only(device).name, only(device).username, only(device).notes, only(device).host);

  test('a refresh on a device that is behind never undoes what the user edited on another one', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(a);
    await editOn(a);
    await a.sync();
    b.clock.tick(const Duration(hours: 1));
    await refresh(b);
    expect(only(b).name, 'web');
    await syncBoth();
    for (final device in [a, b]) {
      expect(shown(device), ('My web', 'deploy', 'ask Dana', '203.0.113.1'));
    }
  });

  test(
    'neither does one that changes a host both devices have, and the change of the cloud arrives after it',
    () async {
      clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
      await refresh(a);
      await syncBoth();
      await editOn(a);
      await a.sync();
      clouds.droplets[0] = droplet(1, 'web-1', publicIp: '203.0.113.9');
      b.clock.tick(const Duration(hours: 1));
      await refresh(b);
      await syncBoth();
      expect(shown(a), ('My web', 'deploy', 'ask Dana', '203.0.113.1'));
      await refresh(b);
      await syncBoth();
      for (final device in [a, b]) {
        expect(shown(device), ('My web', 'deploy', 'ask Dana', '203.0.113.9'));
      }
    },
  );

  test('an edit that waits to be sent still counts as the newest after a refresh on the same device', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(a);
    await syncBoth();
    await b.vault.put(only(b).copyWith(name: 'Older name'));
    b.clock.tick(const Duration(hours: 1));
    await b.sync();
    a.clock.tick(const Duration(minutes: 30));
    await editOn(a);
    clouds.droplets[0] = droplet(1, 'web', publicIp: '203.0.113.9');
    await refresh(a);
    await syncBoth();
    expect(shown(b), ('My web', 'deploy', 'ask Dana', '203.0.113.9'));
  });

  test('a refresh with an old key never puts it back over the new one', () async {
    final old = a.vault.cloudLinks.single;
    final newToken = testSecret();
    a.clock.tick();
    await a.vault.put(linkWith(old.id, old.groupId, newToken));
    await a.sync();
    b.clock.tick(const Duration(hours: 1));
    await refresh(b);
    await syncBoth();
    for (final device in [a, b]) {
      expect(device.vault.cloudLinks.single.credentials['token'] == newToken, isTrue);
    }
  });

  test('a refresh syncs first, so a host deleted on another device does not come back', () async {
    clouds.droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    await refresh(a);
    await syncBoth();
    a.clock.tick();
    await a.vault.delete(only(a).id);
    await a.sync();
    clouds.droplets[0] = droplet(1, 'web-1', publicIp: '203.0.113.9');
    final refresher = refresherOf(b)
      ..pullFirst = () async {
        await b.sync();
        return b.engine.problem == null;
      };
    final result = await refresher.refresh(b.vault.cloudLinks.single);
    await syncBoth();
    expect(result!.deletedByUser, 1);
    expect([...a.vault.hosts, ...b.vault.hosts], isEmpty);
  });

  test('an account unlinked on one device stays unlinked after a refresh on another', () async {
    await a.vault.delete(a.vault.cloudLinks.single.id);
    await a.sync();
    b.clock.tick(const Duration(hours: 1));
    await refresh(b);
    await syncBoth();
    expect([...a.vault.cloudLinks, ...b.vault.cloudLinks], isEmpty);
  });
}
