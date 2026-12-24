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

  Future<void> edit(Device device, String id, String name) async {
    device.clock.tick();
    await device.vault.put(host(id, name));
    await device.sync();
  }

  Future<void> signOutAndIn(Device device, {String at = address}) async {
    final account = device.vault.account!;
    await device.vault.setAccount(null);
    await device.vault.setAccount(
      SyncAccount(
        server: at,
        email: account.email,
        deviceId: account.deviceId,
        deviceName: account.deviceName,
        token: device == a ? server.tokenA : server.tokenB,
      ),
    );
  }

  Future<void> uploadAndSync(Device device) async {
    expect(device.engine.problem, SyncProblem.serverBehind);
    await device.vault.uploadAgain();
    await device.sync();
  }

  List<String> names(Device device) => [for (final h in device.vault.hosts) h.name];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-restore');
    server = FakeSyncServer();
    a = await firstDevice();
    b = await secondDevice(a);
    b.clock.tick(const Duration(seconds: 30));
  });

  tearDown(() async {
    for (final device in devices) {
      await device.engine.idle;
      await device.vault.flush();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });

  test('two devices that move to a new server keep the newest edit, not the one with more versions', () async {
    final id = a.vault.newId(), gone = a.vault.newId();
    for (final name in ['v1', 'v2', 'v3', 'v4']) {
      await edit(a, id, name);
    }
    await a.vault.put(host(gone, 'Old'));
    await a.sync();
    await b.sync();

    server = FakeSyncServer();
    await signOutAndIn(a, at: 'https://new.example.test');
    await a.sync();
    await edit(a, id, 'newest');
    await edit(a, id, 'the very newest');
    await signOutAndIn(b, at: 'https://new.example.test');
    for (final device in [b, a, b]) {
      await device.sync();
      expect(device.engine.problem, isNull);
    }
    expect([names(a), names(b)], everyElement(['Old', 'the very newest']));
  });

  test('a damaged entry does not stop a move to a new server', () async {
    final id = a.vault.newId(), damaged = a.vault.newId();
    await edit(a, id, 'Database');
    await edit(a, damaged, 'v1');
    await edit(a, damaged, 'v2');
    final account = a.vault.account!;
    await a.vault.setAccount(null);
    a.vault.lock();
    final file = a.readFile();
    final record = (file['records'] as List).cast<Map<String, dynamic>>().singleWhere((r) => r['id'] == damaged);
    final ct = base64.decode(record['ct'] as String);
    ct[0] ^= 1;
    record['ct'] = base64.encode(ct);
    a.file.writeAsStringSync(jsonEncode(file));
    await a.vault.load();
    await a.vault.unlock(password);
    expect(a.vault.damaged, [damaged]);

    server = FakeSyncServer();
    await a.vault.setAccount(
      SyncAccount(
        server: 'https://new.example.test',
        email: account.email,
        deviceId: account.deviceId,
        deviceName: account.deviceName,
        token: server.tokenA,
      ),
    );
    await a.sync();
    expect(a.engine.problem, isNull);
    expect(server.records.keys, [id]);
    expect(a.vault.waitingChanges, 0);
  });

  test('after a restore, a device that signs out and in never replaces a newer edit with its older one', () async {
    final id = a.vault.newId();
    await edit(a, id, 'v1');
    await edit(a, id, 'v2');
    final restore = backup();
    await edit(b, id, 'v3');
    await edit(b, id, 'older, as version 4');
    await a.sync();
    a.clock.tick(const Duration(hours: 1));
    await a.vault.put(host(id, 'newest'));

    restore();
    await signOutAndIn(a);
    await a.sync();
    await uploadAndSync(a);
    expect(server.records[id]!['version'], 3);

    await signOutAndIn(b);
    await b.sync();
    expect(server.records[id]!['version'], 3, reason: 'nothing old was sent over it');
    await uploadAndSync(b);
    await a.sync();
    for (final device in [a, b]) {
      expect(names(device), ['newest']);
      expect(device.engine.problem, isNull);
    }
  });

  test('two different entries with one version number are noticed, and the newer edit reaches both', () async {
    final id = a.vault.newId();
    await edit(a, id, 'v1');
    await b.sync();
    final restore = backup();
    await edit(a, id, 'from A');
    restore();
    b.clock.tick(const Duration(hours: 1));
    await edit(b, id, 'from B');

    await a.sync();
    expect(names(a), ['from A']);
    expect(a.engine.problem, SyncProblem.serverBehind);
    await a.sync();
    expect(a.engine.problem, SyncProblem.serverBehind, reason: 'until the user decides');
    await uploadAndSync(a);
    await b.sync();
    for (final device in [a, b]) {
      expect(names(device), ['from B']);
      expect(device.engine.problem, isNull);
    }
  });

  test('an entry added after a restore reaches a device that had pulled further, at the next unlock', () async {
    final id = a.vault.newId();
    await edit(a, id, 'Database');
    await b.sync();
    final restore = backup();
    for (final name in ['v2', 'v3', 'v4', 'v5', 'v6']) {
      await edit(a, id, name);
    }
    restore();
    final added = b.vault.newId();
    await edit(b, added, 'Added on B');

    a.vault.lock();
    await a.vault.unlock(password);
    await a.engine.idle;
    expect(names(a), ['Added on B', 'v6']);
    expect(a.engine.problem, SyncProblem.serverBehind);
    await uploadAndSync(a);
    await b.sync();
    for (final device in [a, b]) {
      expect(names(device), ['Added on B', 'v6']);
      expect(device.engine.problem, isNull);
    }
  });

  test(
    'an entry the restored server lost is noticed at sign-in without an edit, and the report outlives a restart',
    () async {
      final restore = backup();
      final id = a.vault.newId();
      await edit(a, id, 'Database');
      restore();
      await signOutAndIn(a);
      await a.sync();
      expect(a.engine.problem, SyncProblem.serverBehind);
      await a.vault.flush();

      a.vault.lock();
      await a.vault.unlock(password);
      await a.engine.idle;
      await uploadAndSync(a);
      expect(a.engine.problem, isNull);
      await b.sync();
      expect(names(b), ['Database']);
    },
  );

  test('a deletion the restored server lost is made again, and does not come back', () async {
    final id = a.vault.newId();
    await edit(a, id, 'v1');
    await edit(a, id, 'v2');
    final restore = backup();
    await a.vault.delete(id);
    await a.sync();
    restore();
    await signOutAndIn(a);
    await a.sync();
    await uploadAndSync(a);
    await b.sync();
    expect([...names(a), ...names(b)], isEmpty);
  });

  test('signing out and in does not bring back what another device deleted meanwhile', () async {
    final id = a.vault.newId();
    await edit(a, id, 'Database');
    await b.sync();
    await a.vault.setAccount(null);
    await b.vault.delete(id);
    await b.sync();
    await a.vault.setAccount(accountFor(server.tokenA, 'a'));
    await a.sync();
    await b.sync();
    expect([...names(a), ...names(b)], isEmpty);
    expect(a.engine.problem, isNull);
  });
  test('signing in to another server with the recovery key sends every entry there too', () async {
    final id = a.vault.newId();
    await edit(a, id, 'v1');
    await edit(a, id, 'v2');
    final crypto = await VaultCrypto.load();
    final keys = await crypto.deriveKeys(password, a.vault.kdf);
    server = FakeSyncServer();
    await a.vault.recover(
      vaultId: a.vault.vaultId,
      kdf: a.vault.kdf,
      wrapPw: a.vault.wrapPw,
      vaultKey: crypto.unwrapVaultKey(keys.keyEncryptionKey, a.vault.wrapPw, a.vault.vaultId),
      account: SyncAccount(
        server: 'https://new.example.test',
        email: 'user@example.test',
        deviceId: a.vault.newId(),
        deviceName: 'a',
        token: server.tokenA,
      ),
    );
    keys.dispose();
    await a.sync();
    expect(a.engine.problem, isNull);
    expect(server.records[id]!['version'], 1);
  });
}
