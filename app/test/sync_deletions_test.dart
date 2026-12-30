import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_sync_server.dart';
import 'sync_test.dart' hide main;

void main() {
  late Device a, b;

  Future<void> edit(Device device, String id, String name) {
    device.clock.tick();
    return device.vault.put(host(id, name));
  }

  Future<String> sharedEntry(String name) async {
    final id = a.vault.newId();
    for (final version in ['$name, first', name]) {
      await edit(a, id, version);
      await a.sync();
    }
    for (final device in devices.toList()) {
      await device.sync();
    }
    return id;
  }

  Future<void> moveToTheNewServer(Device device) async {
    await device.vault.setAccount(null);
    await device.vault.setAccount(
      SyncAccount(
        server: 'https://new.example.test',
        email: 'user@example.test',
        deviceId: VaultCrypto.newId(),
        deviceName: device.name,
        token: device == a ? server.tokenA : server.tokenB,
      ),
    );
  }

  void Function() backup() {
    final records = {for (final MapEntry(:key, :value) in server.records.entries) key: Map.of(value)};
    final revision = server.revision;
    return () {
      server.records
        ..clear()
        ..addAll(records);
      server.revision = revision;
    };
  }

  Future<Device> restarted(Device device) async {
    device.vault.lock();
    await device.vault.flush();
    final file = await device.file.copy('${dir.path}/${device.name}-restarted.json');
    final vault = vaultAt('${device.name}-restarted', device.clock);
    await vault.load();
    expect(await vault.unlock(password), isTrue, reason: file.path);
    return Device('${device.name}-restarted', vault, device.clock, engineFor(vault));
  }

  Future<void> expectEverywhere(List<String> names, {List<Device>? on}) async {
    final all = on ?? devices;
    for (final device in [...all, ...all]) {
      await device.sync();
      expect(device.engine.problem, isNull);
    }
    for (final device in all) {
      expect([for (final h in device.vault.hosts) h.name], names, reason: 'on ${device.name}');
      expect(device.vault.dirtyRecords, isEmpty);
    }
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-deletions');
    server = FakeSyncServer();
    a = await firstDevice();
    b = await secondDevice(a);
  });

  tearDown(() async {
    for (final device in devices) {
      await device.engine.idle;
      await device.vault.flush();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });

  group('a deletion that the server made up', () {
    late String id;
    late Map<String, Object?> live;

    setUp(() async {
      id = a.vault.newId();
      await a.vault.put(host(id, 'Database'));
      await a.sync();
      live = Map.of(server.records[id]!);
      server.records[id] = {
        'id': id,
        'version': 9,
        'deleted': true,
        'nonce': null,
        'ct': null,
        'revision': ++server.revision,
      };
      await b.sync();
      expect(b.vault.isDeleted(id), isTrue, reason: 'this device never had it');
    });

    Future<void> uploadAfterTheServerWentBack(Device device) async {
      server.records[id] = {...live, 'revision': ++server.revision};
      await device.sync();
      expect(device.vault.serverBehind, {id});
      await device.vault.uploadAgain();
      await expectEverywhere(['Database'], on: [device, a]);
      expect(server.records[id]!['deleted'], isFalse);
    }

    test('is not made real by uploading the copy of a device', () => uploadAfterTheServerWentBack(b));

    test('nor after a restart', () async => uploadAfterTheServerWentBack(await restarted(b)));

    test('nor when an older version of the app already offered it', () async {
      b.vault.lock();
      await b.vault.flush();
      final file = b.readFile();
      final record = (file['records'] as List).cast<Map<String, dynamic>>().singleWhere((record) => record['id'] == id);
      record
        ..['dirty'] = true
        ..['synced'] = false;
      file['cursor'] = 0;
      await b.file.writeAsString(jsonEncode(file));
      server.records[id] = {...live, 'revision': ++server.revision};
      final updated = await restarted(b);
      await expectEverywhere(['Database'], on: [updated, a]);
      expect(server.records[id]!['deleted'], isFalse);
    });

    test('nor by a move to a new server', () async {
      server = FakeSyncServer();
      await moveToTheNewServer(b);
      await b.sync();
      expect(server.records, isNot(contains(id)));
      await moveToTheNewServer(a);
      await expectEverywhere(['Database'], on: [a, b]);
    });
  });

  group('three devices move to a new server at different times', () {
    late Device c;
    setUp(() async => c = await secondDevice(a, name: 'c'));

    test('what one uploaded there and deleted stays deleted when the others bring their old copy', () async {
      final id = await sharedEntry('Database');
      server = FakeSyncServer();
      await moveToTheNewServer(a);
      await a.sync();
      await a.vault.delete(id);
      await a.sync();
      await moveToTheNewServer(b);
      await b.sync();
      await moveToTheNewServer(c);
      await expectEverywhere([]);
      expect(server.records[id]!['deleted'], isTrue);
    });

    test('what one deleted on the old server, unknown to the others, stays deleted', () async {
      final id = await sharedEntry('Database');
      await a.vault.delete(id);
      await a.sync();
      server = FakeSyncServer();
      await moveToTheNewServer(a);
      await a.sync();
      await moveToTheNewServer(b);
      await moveToTheNewServer(c);
      await expectEverywhere([]);
    });

    test('an old copy on its way when the others upload and delete the entry does not bring it back', () async {
      final id = await sharedEntry('Database');
      server = FakeSyncServer();
      await moveToTheNewServer(a);
      await moveToTheNewServer(b);
      await moveToTheNewServer(c);
      server.duringPush = () async {
        server.duringPush = null;
        await a.sync();
        await a.vault.delete(id);
        await a.sync();
      };
      await b.sync();
      await expectEverywhere([]);
    });

    test('an old copy still waits as an old copy after a restart', () async {
      final id = await sharedEntry('Database');
      server = FakeSyncServer();
      await moveToTheNewServer(b);
      devices.remove(b);
      b = await restarted(b);
      await moveToTheNewServer(a);
      await a.sync();
      await a.vault.delete(id);
      await a.sync();
      await moveToTheNewServer(c);
      await expectEverywhere([]);
    });

    test('an edit that was not sent yet still wins over the deletion', () async {
      final id = await sharedEntry('Database');
      b.clock.tick(const Duration(hours: 1));
      await edit(b, id, 'Still needed');
      server = FakeSyncServer();
      await moveToTheNewServer(a);
      await a.sync();
      await a.vault.delete(id);
      await a.sync();
      await moveToTheNewServer(b);
      await moveToTheNewServer(c);
      await expectEverywhere(['Still needed']);
    });
  });

  group('after the server went back and the entries are uploaded again', () {
    test('a copy does not bring back what was deleted after it was uploaded again elsewhere', () async {
      final id = await sharedEntry('v1');
      final restore = backup();
      await edit(a, id, 'v2');
      for (final device in [a, b, a]) {
        await device.sync();
      }
      restore();
      for (final device in [a, b]) {
        device.vault.lock();
        await device.vault.unlock(password);
        await device.engine.idle;
        expect(device.engine.problem, SyncProblem.serverBehind);
      }
      await b.vault.uploadAgain();
      await b.sync();
      await b.vault.delete(id);
      await b.sync();
      await a.vault.uploadAgain();
      await expectEverywhere([]);
    });

    test('an edit that the deleting device never saw is kept', () async {
      final id = await sharedEntry('v1');
      final restore = backup();
      await edit(a, id, 'v2');
      await a.sync();
      restore();
      await b.vault.delete(id);
      await b.sync();
      final account = a.vault.account!;
      await a.vault.setAccount(null);
      await a.vault.setAccount(account);
      await a.sync();
      expect(a.engine.problem, SyncProblem.serverBehind);
      await a.vault.uploadAgain();
      await expectEverywhere(['v2']);
    });
  });

  group('an entry deleted while an edit of it is on its way', () {
    Future<void> deleteDuringThePush(String id, {Future<void> Function()? then}) async {
      server.duringPush = () async {
        server.duringPush = null;
        await a.vault.delete(id);
        await then?.call();
      };
      await a.sync();
    }

    test('stays deleted, on every device', () async {
      final id = await sharedEntry('Database');
      await edit(a, id, 'Database 2');
      await deleteDuringThePush(id);
      await expectEverywhere([]);
      expect(server.records[id]!['version'], 4);
    });

    test('stays deleted when it was new', () async {
      final id = a.vault.newId();
      await edit(a, id, 'Database');
      await deleteDuringThePush(id);
      await expectEverywhere([]);
      expect(server.records[id]!['deleted'], isTrue);
    });

    test('stays deleted when the vault locks before the answer', () async {
      final id = await sharedEntry('Database');
      await edit(a, id, 'Database 2');
      await deleteDuringThePush(id, then: () async => a.vault.lock());
      expect(server.records[id]!['version'], 3, reason: 'the edit arrived');
      await a.vault.unlock(password);
      await expectEverywhere([]);
    });

    test('stays deleted when no answer came, also after more edits and restarts', () async {
      final id = await sharedEntry('Database');
      await edit(a, id, 'Database 2');
      server.losesPushAnswers = true;
      await a.sync();
      expect(a.engine.problem, SyncProblem.unreachable);
      expect(server.records[id]!['version'], 3, reason: 'the edit arrived');
      devices.remove(a);
      a = await restarted(a);
      await edit(a, id, 'Database 3');
      devices.remove(a);
      a = await restarted(a);
      await a.vault.delete(id);
      server.losesPushAnswers = false;
      await expectEverywhere([]);
    });

    test('is not sent any more when it waited behind a full upload', () async {
      final ids = [for (var i = 0; i <= SyncEngine.pushLimit; i++) a.vault.newId()];
      await a.vault.putAll([for (final id in ids) host(id, 'Host')]);
      await deleteDuringThePush(ids.last);
      expect(server.records, hasLength(ids.length));
      expect(server.records[ids.last], allOf(containsPair('deleted', true), containsPair('version', 1)));
    });

    test('gives way to an edit made elsewhere, for which the server refused the one on its way', () async {
      final id = await sharedEntry('Database');
      await edit(a, id, 'From A');
      await edit(b, id, 'From B');
      await deleteDuringThePush(
        id,
        then: () async {
          await b.sync();
          a.vault.lock();
        },
      );
      await a.vault.unlock(password);
      await expectEverywhere(['From B']);
    });
  });
}
