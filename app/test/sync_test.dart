import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/sync/recovery_key.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/groups.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_sync_server.dart';
import 'test_secrets.dart';

final password = testSecret();
const address = 'https://sync.example.test';

late Directory dir;
late FakeSyncServer server;

/// A controllable clock per device, so conflicts have a known newer side.
class Clock {
  DateTime now = DateTime.utc(2026, 9, 30, 12);
  DateTime call() => now;
  void tick([Duration by = const Duration(minutes: 1)]) => now = now.add(by);
}

/// Every device a test made: the teardown waits for them to go quiet.
final devices = <Device>[];

class Device {
  Device(this.name, this.vault, this.clock, this.engine) {
    devices.add(this);
  }

  final String name;
  final PersonalVault vault;
  final Clock clock;
  final SyncEngine engine;

  File get file => File('${dir.path}/$name.json');
  Map<String, dynamic> readFile() => jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

  Future<void> sync() => engine.sync();
}

SyncEngine engineFor(PersonalVault vault) => SyncEngine(
  vault: vault,
  serverFor: (a) => SyncServer(a, client: server.client),
  // Only explicit syncs in these tests.
  changeDelay: const Duration(days: 1),
  activeInterval: const Duration(days: 1),
  interval: const Duration(days: 1),
);

PersonalVault vaultAt(String name, Clock clock) => PersonalVault(
  crypto: VaultCrypto.load(),
  resolveFile: () async => File('${dir.path}/$name.json'),
  clock: clock.call,
);

SyncAccount accountFor(String token, String deviceName) => SyncAccount(
  server: address,
  email: 'user@example.test',
  deviceId: VaultCrypto.newId(),
  deviceName: deviceName,
  token: token,
);

/// The first device: a new vault, signed in.
Future<Device> firstDevice() async {
  final clock = Clock();
  final vault = vaultAt('a', clock);
  await vault.load();
  await vault.create(password);
  await vault.setAccount(accountFor(server.tokenA, 'a'));
  return Device('a', vault, clock, engineFor(vault));
}

/// Another device of the same account: the vault from the server's keys,
/// opened with the master password, as after sign-in.
Future<Device> secondDevice(Device first, {String name = 'b'}) async {
  final clock = Clock();
  final vault = vaultAt(name, clock);
  await vault.load();
  final crypto = await VaultCrypto.load();
  final keys = await crypto.deriveKeys(password, first.vault.kdf);
  final vaultKey = crypto.unwrapVaultKey(keys.keyEncryptionKey, first.vault.wrapPw, first.vault.vaultId);
  keys.dispose();
  await vault.adopt(
    vaultId: first.vault.vaultId,
    kdf: first.vault.kdf,
    wrapPw: first.vault.wrapPw,
    vaultKey: vaultKey,
    account: accountFor(server.tokenB, name),
  );
  return Device(name, vault, clock, engineFor(vault));
}

HostEntry host(String id, String name) => HostEntry(id: id, name: name, host: 'db.example.com', username: 'ops');

class _FullDisk extends Fake implements File {
  final _answered = Completer<void>();

  Future<void> answer() async {
    if (!_answered.isCompleted) _answered.complete();
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    await _answered.future;
    throw const FileSystemException('disk full');
  }
}

void main() {
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-sync');
    server = FakeSyncServer();
  });
  tearDown(() async {
    // Unlocking starts a sync that may still be saving the vault: let every
    // device finish before its folder goes.
    for (final d in devices) {
      await d.engine.idle;
      await d.vault.flush();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });

  test('an import that cannot be written while a sync runs leaves nothing here and sends nothing', () async {
    final a = await firstDevice();
    await a.vault.put(host(a.vault.newId(), 'Mine'));
    await a.sync();
    await a.sync();
    final disk = _FullDisk();
    final import = IOOverrides.runZoned(
      () => a.vault.addAllOrNone([for (var i = 0; i < 600; i++) host('new-$i', 'New $i')]),
      createFile: (_) => disk,
    );
    final failed = expectLater(import, throwsA(isA<FileSystemException>()));
    server.duringPush = disk.answer;
    await a.sync();
    await disk.answer();
    await failed;
    await a.sync();
    expect(server.records.length, 1);
    expect(a.vault.hosts.single.name, 'Mine');
    expect(a.vault.dirtyRecords, isEmpty);
  });

  test('folding a group on a device that was offline takes back no setting of another device', () async {
    final a = await firstDevice();
    await a.vault.putAll([host('web', 'Web').copyWith(group: 'Office'), const PreferencesEntry(autoLockMinutes: 60)]);
    await a.sync();
    final b = await secondDevice(a);
    await b.sync();
    a.clock.tick();
    await a.vault.put(a.vault.preferences.copyWith(autoLockMinutes: () => 5));
    await a.sync();
    b.clock.tick(const Duration(hours: 1));
    await foldGroup(b.vault, 'Office', folded: true);
    await b.sync();
    await a.sync();
    expect(
      [
        for (final device in [a, b]) device.vault.preferences.autoLockMinutes,
      ],
      [5, 5],
    );
  });

  group('a restore of an older copy keeps the newer one of another device', () {
    late Device a, b;
    final backup = [host('both', 'Older'), host('only-in-backup', 'Restored')];
    setUp(() async {
      a = await firstDevice();
      await a.vault.put(host('both', 'Newer'));
      await a.sync();
      b = await secondDevice(a);
      b.clock.tick();
    });
    Future<void> pull() => b.vault.applyPulled(a.vault.storedRecords.toList(), server.revision);
    Future<void> newerIsEverywhere() async {
      await b.sync();
      await a.sync();
      for (final device in [a, b]) {
        expect({for (final h in device.vault.hosts) h.id: h.name}, {'both': 'Newer', 'only-in-backup': 'Restored'});
      }
    }

    test('that arrives while the restore waits for its turn', () async {
      final restore = importBackup(b.vault, backup);
      await pull();
      expect(await restore, (added: 1, kept: 1));
      await newerIsEverywhere();
    });

    test('that arrives while the restore is written', () async {
      Future<void>? pulled;
      final result = await IOOverrides.runZoned(
        () => importBackup(b.vault, backup),
        createFile: (path) {
          if (path.endsWith('.tmp')) pulled ??= Zone.root.run(pull);
          return Zone.root.run(() => File(path));
        },
      );
      expect(result, (added: 1, kept: 1));
      expect(
        [for (final r in b.readFile()['records'] as List) (r['id'], r['dirty'])],
        [('both', false), ('only-in-backup', true)],
      );
      await pulled;
      await newerIsEverywhere();
    });

    test('that arrives after the restore', () async {
      expect(await importBackup(b.vault, backup), (added: 2, kept: 0));
      await newerIsEverywhere();
    });
  });

  test('two devices converge: additions, edits, and deletions reach each other', () async {
    final a = await firstDevice();
    final hostId = a.vault.newId(), keyId = a.vault.newId();
    await a.vault.put(host(hostId, 'Database'));
    final keyMaterial = testSecret();
    await a.vault.put(KeyEntry(id: keyId, name: 'Laptop', privateKey: keyMaterial));
    await a.sync();
    expect(a.vault.dirtyRecords, isEmpty);
    expect(a.engine.problem, isNull);

    final b = await secondDevice(a);
    await b.sync();
    expect(b.vault.hosts.single.name, 'Database');
    expect(b.vault.keys.single.privateKey == keyMaterial, isTrue, reason: 'the private key');

    await b.vault.put(host(hostId, 'Primary database'));
    await b.vault.delete(keyId);
    await b.sync();
    await a.sync();
    expect(a.vault.hosts.single.name, 'Primary database');
    expect(a.vault.keys, isEmpty);
    expect(server.records[keyId]!['deleted'], isTrue, reason: 'a deletion is kept as a tombstone');
    expect(server.records[keyId]!['ct'], isNotNull, reason: 'with its marker, which a.vault checked');
  });

  test('a deletion from the server alone deletes nothing: without a marker, or with one that does not open', () async {
    final a = await firstDevice();
    final first = a.vault.newId(), second = a.vault.newId(), never = a.vault.newId();
    await a.vault.put(host(first, 'Database'));
    await a.vault.put(host(second, 'Web'));
    await a.sync();
    final b = await secondDevice(a);
    await b.sync();
    expect(b.vault.hosts, hasLength(2));

    // The server makes tombstones up: one bare, one with a marker taken from
    // another record (it opens with the vault key, but not for this record).
    final borrowed = server.records[second]!;
    server.records[first] = {
      'id': first,
      'version': 2,
      'deleted': true,
      'nonce': null,
      'ct': null,
      'revision': ++server.revision,
    };
    server.records[second] = {...borrowed, 'version': 2, 'deleted': true, 'revision': ++server.revision};
    // And one for a record no device has: nothing to delete, taken as it is.
    server.records[never] = {
      'id': never,
      'version': 1,
      'deleted': true,
      'nonce': null,
      'ct': null,
      'revision': ++server.revision,
    };
    await b.sync();
    expect(b.vault.hosts.map((h) => h.name).toSet(), {'Database', 'Web'});
    expect(b.vault.damaged.toSet(), {first, second});
  });

  test('the server never receives plaintext', () async {
    final a = await firstDevice();
    await a.vault.put(host(a.vault.newId(), 'Very secret name'));
    String? sent;
    server.duringPush = () async => sent = jsonEncode(server.records);
    await a.sync();
    final stored = jsonEncode(server.records);
    for (final text in [stored, sent ?? '']) {
      expect(text.contains('Very secret name'), isFalse);
      expect(text.contains('db.example.com'), isFalse);
    }
  });

  test('a conflict goes to the newer edit, on both devices', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Original'));
    await a.sync();
    final b = await secondDevice(a);
    await b.sync();

    // B edits later than A, but A reaches the server first.
    await a.vault.put(host(id, 'Edit from A'));
    b.clock.tick(const Duration(hours: 1));
    await b.vault.put(host(id, 'Edit from B'));
    await a.sync();
    await b.sync();
    await a.sync();
    expect(a.vault.hosts.single.name, 'Edit from B');
    expect(b.vault.hosts.single.name, 'Edit from B');

    // Now the device that pushes last holds the older edit: it gives way.
    a.clock.tick(const Duration(hours: 2));
    await a.vault.put(host(id, 'Newer from A'));
    await a.sync();
    await b.vault.put(host(id, 'Older from B'));
    await b.sync();
    await a.sync();
    expect(b.vault.hosts.single.name, 'Newer from A');
    expect(a.vault.hosts.single.name, 'Newer from A');
    expect([a.vault.dirtyRecords, b.vault.dirtyRecords], [isEmpty, isEmpty]);
  });

  test('an edit wins against a concurrent deletion, so no edit is lost', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Original'));
    await a.sync();
    final b = await secondDevice(a);
    await b.sync();

    await a.vault.delete(id);
    await b.vault.put(host(id, 'Still needed'));
    await a.sync();
    await b.sync();
    await a.sync();
    expect(a.vault.hosts.single.name, 'Still needed');
    expect(b.vault.hosts.single.name, 'Still needed');
  });

  test('an edit made while its earlier version is on the way is not lost', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'First'));
    server.duringPush = () async {
      server.duringPush = null;
      a.clock.tick();
      await a.vault.put(host(id, 'Second'));
    };
    await a.sync();
    // The first push stored "First"; the second edit went in a later round
    // of the same sync, as the next version.
    expect(server.pushes, greaterThan(1));
    expect(server.records[id]!['version'], 2);
    expect(a.vault.dirtyRecords, isEmpty);

    final b = await secondDevice(a);
    await b.sync();
    expect(b.vault.hosts.single.name, 'Second');
  });

  test('a vault used before it had an account uploads whole, from any local version', () async {
    final a = await firstDevice();
    await a.vault.setAccount(null);
    final id = a.vault.newId();
    await a.vault.put(host(id, 'v1'));
    // Local versions go up while nothing is accepted: simulate an old vault
    // file whose records were at higher versions.
    final j = a.readFile();
    (j['records'] as List).cast<Map<String, dynamic>>().single
      ..['version'] = 1
      ..['dirty'] = false;
    a.file.writeAsStringSync(jsonEncode(j));
    final reopened = vaultAt('a', a.clock);
    await reopened.load();
    await reopened.unlock(password);
    await reopened.put(host(id, 'v2'));
    await reopened.setAccount(accountFor(server.tokenA, 'a'));
    expect(reopened.dirtyRecords.single.version, 2);

    await engineFor(reopened).sync();
    expect(server.records[id]!['version'], 1, reason: 'a record new to the server starts at version 1');
    expect(reopened.dirtyRecords, isEmpty);
    final b = await secondDevice(Device('a', reopened, a.clock, a.engine));
    await b.sync();
    expect(b.vault.hosts.single.name, 'v2');
  });

  test('a format 1 vault file loads as never synced', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Old'));
    final j = a.readFile()
      ..['format'] = 1
      ..remove('cursor')
      ..remove('account');
    for (final r in (j['records'] as List).cast<Map<String, dynamic>>()) {
      r.remove('dirty');
    }
    a.file.writeAsStringSync(jsonEncode(j));
    final old = vaultAt('a', a.clock);
    await old.load();
    expect(await old.unlock(password), isTrue);
    expect(old.cursor, 0);
    expect(old.account == null, isTrue, reason: 'no account');
    expect(old.dirtyRecords.map((r) => r.id), [id]);
    expect(old.hosts.single.name, 'Old');
  });

  test('a server record that does not decrypt is reported and replaces nothing', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Good'));
    await a.sync();
    final b = await secondDevice(a);
    await b.sync();

    // The server (or someone in its place) changes the ciphertext.
    final ct = base64.decode(server.records[id]!['ct'] as String);
    ct[0] ^= 1;
    server.records[id]!
      ..['ct'] = base64.encode(ct)
      ..['version'] = 2
      ..['revision'] = ++server.revision;
    await b.sync();
    expect(b.vault.hosts.single.name, 'Good');
    expect(b.vault.damaged, [id]);
  });

  test('a stored version never goes down', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'v1'));
    await a.sync();
    await a.vault.put(host(id, 'v2'));
    await a.sync();
    final v1 = Map<String, dynamic>.of(server.records[id]!);

    // Replay version 1 with a newer revision, as a server rolled back might.
    final b = await secondDevice(a);
    await b.sync();
    server.records[id] = {...v1, 'revision': ++server.revision};
    await b.sync();
    expect(b.vault.hosts.single.name, 'v2');
  });

  test('a server that went back is reported; the change waits until the user uploads again', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    for (final name in ['v1', 'v2', 'v3']) {
      a.clock.tick();
      await a.vault.put(host(id, name));
      await a.sync();
    }
    final older = {...server.records[id]!, 'version': 1};
    // The restored server knows only version 1, from before the backup.
    server.records[id] = older;
    a.clock.tick();
    await a.vault.put(host(id, 'after restore'));
    await a.sync();
    expect(a.engine.problem, SyncProblem.serverBehind);
    expect(a.vault.dirtyRecords, hasLength(1), reason: 'the change waits');
    expect(server.records[id]!['version'], 1, reason: 'nothing re-encrypted for the old version');

    // The user knows it was restored from a backup.
    await a.vault.uploadAgain();
    await a.sync();
    expect(a.engine.problem, isNull);
    expect(a.vault.dirtyRecords, isEmpty);
    expect(server.records[id]!['version'], 2);
    final b = await secondDevice(a);
    await b.sync();
    expect(b.vault.hosts.single.name, 'after restore');
  });

  test('a server that says it never had a record it accepted is reported too', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Database'));
    await a.sync();
    server.records.remove(id);
    a.clock.tick();
    await a.vault.put(host(id, 'Database 2'));
    await a.sync();
    expect(a.engine.problem, SyncProblem.serverBehind);
    expect(server.records.containsKey(id), isFalse);
  });

  test('pushes stay within the server limits on count and size', () {
    StoredRecord record(int bytes) =>
        StoredRecord(id: 'r', version: 1, sealed: Sealed(Uint8List(24), Uint8List(bytes)), dirty: true);
    final many = List.generate(1200, (_) => record(100));
    expect(SyncEngine.pushChunks(many).map((c) => c.length), [500, 500, 200]);
    final big = List.generate(20, (_) => record(1024 * 1024));
    final sizes = SyncEngine.pushChunks(big).map((c) => c.length).toList();
    expect(sizes, [7, 7, 6]);
    expect(SyncEngine.pushChunks([record(SyncEngine.pushBytes + 1)]).single, hasLength(1));
    expect(SyncEngine.pushChunks([]), isEmpty);
  });

  test('a large vault pulls in pages', () async {
    final a = await firstDevice();
    for (var i = 0; i < 7; i++) {
      await a.vault.put(host(a.vault.newId(), 'Host $i'));
    }
    await a.sync();
    server.pullLimit = 3;
    final b = await secondDevice(a);
    await b.sync();
    expect(b.vault.hosts, hasLength(7));
    expect(b.vault.cursor, server.revision);
  });

  test('sync reports what stops it', () async {
    final a = await firstDevice();
    await a.vault.put(host(a.vault.newId(), 'x'));
    server.refuse = 'email_not_verified';
    await a.sync();
    expect(a.engine.problem, SyncProblem.emailNotConfirmed);
    expect(a.vault.dirtyRecords, hasLength(1));

    server.refuse = null;
    server.tokens.remove(server.tokenA);
    await a.sync();
    expect(a.engine.problem, SyncProblem.signedOut);

    server.tokens.add(server.tokenA);
    await a.sync();
    expect(a.engine.problem, isNull);
    expect(a.vault.dirtyRecords, isEmpty);
  });

  test('the device token is sealed in the vault file and returns on unlock', () async {
    final a = await firstDevice();
    expect(a.file.readAsStringSync().contains(server.tokenA), isFalse, reason: 'the device token');
    expect(a.file.readAsStringSync().contains('user@example.test'), isFalse);
    a.vault.lock();
    expect(a.vault.account == null, isTrue, reason: 'no account');
    await a.vault.unlock(password);
    expect(a.vault.account!.token == server.tokenA, isTrue, reason: 'the device token');
  });

  test('a value or a document from a newer version never stops sync, and stays as it is', () async {
    final a = await firstDevice();
    final known = a.vault.newId(), mosh = a.vault.newId(), later = a.vault.newId();
    final futureHost = {...host(mosh, 'From the future').dataJson(), 'protocol': 'mosh', 'mosh_port': 60001};
    await a.vault.putAll([
      host(known, 'Database'),
      UnknownEntry(id: mosh, type: HostEntry.recordType, data: futureHost),
      UnknownEntry(id: later, type: HostEntry.recordType, data: host(later, 'Later').dataJson(), schema: 2),
    ]);
    await a.sync();

    final b = await secondDevice(a);
    await b.sync();
    expect(b.engine.problem, isNull);
    expect(b.vault.hosts.map((h) => h.name), ['Database']);
    expect(b.vault.damaged, isEmpty);

    await b.vault.put(host(known, 'Renamed'));
    await b.sync();
    b.vault.lock();
    expect(await b.vault.unlock(password), isTrue);
    expect(b.vault.hosts.map((h) => h.name), ['Renamed']);
    expect(b.vault.entry<HostEntry>(mosh), isNull);
    expect(b.vault.entry<UnknownEntry>(mosh)!.data, futureHost);
    expect(b.vault.entry<UnknownEntry>(later)!.schema, 2);
  });

  test('signing out and in to a new server sends every entry as new, without a warning', () async {
    final a = await firstDevice();
    final id = a.vault.newId(), gone = a.vault.newId();
    await a.vault.putAll([host(id, 'Database'), host(gone, 'Old')]);
    await a.sync();
    await a.vault.put(host(id, 'Database 2'));
    await a.sync();
    await a.vault.delete(gone);
    await a.sync();

    await a.vault.setAccount(null);
    server = FakeSyncServer();
    await a.vault.setAccount(
      SyncAccount(
        server: 'https://new.example.test',
        email: 'user@example.test',
        deviceId: VaultCrypto.newId(),
        deviceName: 'a',
        token: server.tokenA,
      ),
    );
    await a.sync();
    expect(a.engine.problem, isNull);
    expect(a.vault.dirtyRecords, isEmpty);
    expect(server.records[id]!['version'], 1);
    final b = await secondDevice(a);
    await b.sync();
    expect(b.vault.hosts.single.name, 'Database 2');
  });

  test('a new account on the same server gets every entry as new', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Database'));
    await a.sync();
    await a.vault.put(host(id, 'Database 2'));
    await a.sync();
    await a.vault.setAccount(null);
    server.records.clear();
    await a.vault.setAccount(accountFor(server.tokenA, 'a'), newAccount: true);
    await a.sync();
    expect(a.engine.problem, isNull);
    expect(server.records[id]!['version'], 1);
  });

  test('a server that names another address does not become another server at the next sign-in', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Database'));
    await a.sync();
    final old = Map.of(server.records[id]!);
    await a.vault.delete(id);
    await a.sync();
    server.account = {'email': 'other@example.test'};
    await a.engine.loadDetails();
    expect(a.vault.account!.email, 'other@example.test');
    server.records[id] = old;
    await a.vault.setAccount(null);
    await a.vault.setAccount(accountFor(server.tokenA, 'a'));
    await a.sync();
    expect((a.vault.hosts.length, a.engine.problem), (0, SyncProblem.serverBehind));
  });

  test('signing out and in to the same account still notices a server that went back', () async {
    final a = await firstDevice();
    final id = a.vault.newId();
    await a.vault.put(host(id, 'Database'));
    await a.sync();
    final old = Map.of(server.records[id]!);
    await a.vault.put(host(id, 'Database 2'));
    await a.sync();
    await a.vault.put(host(id, 'Database 3'));
    await a.sync();
    server.records[id] = old;
    await a.vault.setAccount(null);
    await a.vault.setAccount(accountFor(server.tokenA, 'a'));
    await a.sync();
    expect(a.engine.problem, SyncProblem.serverBehind);
    expect(a.vault.hosts.single.name, 'Database 3');
  });

  test('the answer to a request sent before signing out changes nothing after it', () async {
    final a = await firstDevice();
    await a.vault.put(host(a.vault.newId(), 'Database'));
    server.duringPush = () => a.vault.setAccount(null);
    await a.sync();
    expect(a.vault.dirtyRecords, hasLength(1), reason: 'whatever account comes next still gets it');
  });

  test('a change is sent within about a second, and coming to the front fetches', () async {
    final a = await firstDevice();
    await a.sync();
    final live = SyncEngine(
      vault: a.vault,
      serverFor: (address) => SyncServer(address, client: server.client),
    );
    addTearDown(live.dispose);
    await a.vault.put(host(a.vault.newId(), 'Database'));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(server.records, hasLength(1));

    final b = await secondDevice(a);
    await b.sync();
    await b.vault.put(host(b.vault.newId(), 'From elsewhere'));
    await b.sync();
    live.active = false;
    expect(a.vault.hosts, hasLength(1));
    live.active = true;
    await live.idle;
    expect(a.vault.hosts, hasLength(2));
  });

  test('while the app is in front, changes from elsewhere arrive on their own', () async {
    final a = await firstDevice();
    await a.sync();
    final b = await secondDevice(a);
    final live = SyncEngine(
      vault: a.vault,
      serverFor: (address) => SyncServer(address, client: server.client),
      activeInterval: const Duration(milliseconds: 50),
    );
    addTearDown(live.dispose);
    await live.sync();
    await b.vault.put(host(b.vault.newId(), 'From elsewhere'));
    await b.sync();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(a.vault.hosts.single.name, 'From elsewhere');

    await live.idle;
    final written = a.file.lastModifiedSync();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(a.file.lastModifiedSync(), written, reason: 'a sync with nothing new writes nothing');
  });

  test('recovery keys: written with a checksum, forgiving of case and look-alike letters', () async {
    final crypto = await VaultCrypto.load();
    final codec = RecoveryKeyCodec(crypto);
    final key = crypto.newRecoveryKey();
    final written = codec.encode(key);
    expect(written.replaceAll('-', '').length, RecoveryKeyCodec.length);
    expect(written.split('-').first.length, 4);
    expect(sameValues(codec.decode(written), key), isTrue, reason: 'read back');
    expect(sameValues(codec.decode(written.toLowerCase().replaceAll('-', ' ')), key), isTrue, reason: 'any case');
    expect(sameValues(codec.decode(written.replaceAll('0', 'O').replaceAll('1', 'I')), key), isTrue, reason: 'O and I');

    // One wrong character is caught before any network request.
    final chars = written.split('');
    final i = chars.indexWhere((c) => c != '-');
    chars[i] = chars[i] == 'A' ? 'B' : 'A';
    expect(codec.decode(chars.join()) == null, isTrue, reason: 'refused');
    expect(codec.decode(written.substring(0, written.length - 1)) == null, isTrue, reason: 'refused');
    expect(codec.decode('${written}U') == null, isTrue, reason: 'refused');

    final keys = crypto.recoveryKeys(Uint8List.fromList(key));
    final again = crypto.recoveryKeys(codec.decode(written)!);
    expect(sameValues(keys.authKey.extractBytes(), again.authKey.extractBytes()), isTrue, reason: 'the same auth key');
    expect(sameValues(keys.authKey.extractBytes(), keys.wrapKey.extractBytes()), isFalse, reason: 'two different keys');
  });
}
