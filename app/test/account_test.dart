import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_sync_server.dart';
import 'test_secrets.dart';

const address = 'https://sync.example.test';
const email = 'user@example.test';
final password = testSecret();
final newPassword = testSecret();

late Directory dir;
late FakeSyncServer server;
final devices = <Device>[];

/// One device: its vault, sync engine, and account service.
class Device {
  Device(this.name)
    : vault = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name.json')) {
    engine = SyncEngine(
      vault: vault,
      serverFor: (a) => SyncServer(a, client: server.client),
      changeDelay: const Duration(days: 1),
      activeInterval: const Duration(days: 1),
      interval: const Duration(days: 1),
    );
    accounts = AccountService(vault: vault, engine: engine);
    devices.add(this);
  }

  final String name;
  final Vault vault;
  late final SyncEngine engine;
  late final AccountService accounts;

  Future<Device> load() async {
    await vault.load();
    return this;
  }

  /// Locks and unlocks again: true when [secret] opens the vault on disk.
  Future<bool> opensWith(String secret) async {
    vault.lock();
    final reopened = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name.json'));
    await reopened.load();
    final ok = await reopened.unlock(secret);
    if (ok) await vault.unlock(secret);
    return ok;
  }
}

/// The first device: a vault with a host, registered. Returns the recovery key.
Future<(Device, String)> registered() async {
  final a = await Device('a').load();
  await a.vault.create(password);
  await a.vault.put(HostEntry(id: a.vault.newId(), name: 'Database', host: 'db.example.com', username: 'ops'));
  final rk = await a.accounts.newRecoveryKey(password);
  await a.accounts.register(
    address: address,
    email: email,
    password: password,
    recoveryKey: rk,
    locale: 'en',
    deviceName: 'Office PC',
  );
  await a.engine.sync();
  return (a, rk);
}

/// A second device that signed in and was approved.
Future<Device> secondDevice() async {
  final b = await Device('b').load();
  final pending = (await b.accounts.signIn(address: address, email: email, password: password, deviceName: 'Phone'))!;
  server.devices[pending.pending.deviceId]!['status'] = 'active';
  expect(await pending.collect(), isTrue);
  await b.engine.sync();
  return b;
}

void main() {
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-account');
    server = FakeSyncServer();
  });
  tearDown(() async {
    // Unlocking starts a sync; let every one finish before the files go.
    for (final d in devices) {
      await d.engine.sync();
      d.engine.dispose();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });

  test('changing the master password re-wraps the same vault and signs out the other devices', () async {
    final (a, _) = await registered();
    final b = await secondDevice();

    await expectLater(
      a.accounts.changePassword(current: 'not-the-password', newPassword: newPassword),
      throwsA(isA<WrongMasterPassword>()),
    );
    expect(server.passwordChanges, 0);

    await a.accounts.changePassword(current: password, newPassword: newPassword);
    expect(server.passwordChanges, 1);
    expect(await a.opensWith(password), isFalse);
    expect(await a.opensWith(newPassword), isTrue);
    expect(a.vault.hosts.single.name, 'Database', reason: 'the records were not touched');

    await b.engine.sync();
    expect(b.engine.problem, SyncProblem.signedOut, reason: 'the other device was signed out');
  });

  test('a device signing in after a password change elsewhere takes the new password', () async {
    final (a, _) = await registered();
    final b = await secondDevice();
    await a.accounts.changePassword(current: password, newPassword: newPassword, signOutOtherDevices: false);

    // Still signed in, B signs in again with the new password: its own vault
    // file then opens with the new password, not the old one.
    expect(await b.accounts.signIn(address: address, email: email, password: newPassword, deviceName: 'Phone'), isNull);
    expect(await b.opensWith(password), isFalse);
    expect(await b.opensWith(newPassword), isTrue);
  });

  test('weak key derivation settings from a server are refused before anything is derived or sent', () async {
    await registered();
    final c = await Device('c').load();
    for (final weak in [
      {'alg': 'argon2id13', 'ops': 1, 'mem': 67108864, 'salt': 'AAAAAAAAAAAAAAAAAAAAAA=='},
      {'alg': 'argon2id13', 'ops': 3, 'mem': 8192, 'salt': 'AAAAAAAAAAAAAAAAAAAAAA=='},
      {'alg': 'argon2id13', 'ops': 3, 'mem': 67108864, 'salt': 'AAAA'},
    ]) {
      server
        ..preloginKdf = weak
        ..paths.clear();
      await expectLater(
        c.accounts.signIn(address: address, email: email, password: password, deviceName: 'Laptop'),
        throwsA(isA<UnsafeKdf>()),
      );
      expect(
        server.paths.where((p) => p != '/api/info' && p != '/api/health/ready'),
        ['/api/account/prelogin'],
        reason: 'no key proving the password went out',
      );
    }
  });

  test('the recovery key sets a new password and opens the vault on a new device', () async {
    final (a, rk) = await registered();
    final c = await Device('c').load();

    final typo = '${rk.substring(0, rk.length - 1)}${rk.endsWith('0') ? '1' : '0'}';
    await expectLater(
      c.accounts.recover(
        address: address,
        email: email,
        recoveryKey: typo,
        newPassword: newPassword,
        deviceName: 'New laptop',
      ),
      throwsA(isA<InvalidRecoveryKey>()),
    );

    await c.accounts.recover(
      address: address,
      email: email,
      recoveryKey: rk.toLowerCase(),
      newPassword: newPassword,
      deviceName: 'New laptop',
    );
    expect(c.vault.status, VaultStatus.unlocked);
    await c.engine.sync();
    expect(c.vault.hosts.single.name, 'Database');
    expect(await c.opensWith(newPassword), isTrue);

    await a.engine.sync();
    expect(a.engine.problem, SyncProblem.signedOut, reason: 'recovery signs out every other device');
  });

  test('a recovery that cannot be saved leaves a vault that works, and can be done again on a new device', () async {
    final (a, rk) = await registered();
    final c = await Device('c').load();
    for (final device in [a, c]) {
      device.vault.lock();
      final full = Directory('${dir.path}/${device.name}.json.$pid.tmp')..createSync();
      Future<void> recover() => device.accounts.recover(
        address: address,
        email: email,
        recoveryKey: rk,
        newPassword: newPassword,
        deviceName: device.name,
      );
      await expectLater(recover(), throwsA(isA<FileSystemException>()));
      full.deleteSync();
      if (device == c) await recover();
      await device.vault.put(HostEntry(id: device.vault.newId(), name: 'New', host: 'new.test', username: 'ops'));
      expect(await device.opensWith(newPassword), isTrue);
      expect(device.vault.damaged, isEmpty);
      expect(device.vault.hosts.map((host) => host.name), contains('New'));
    }
  });

  test('recovery on the device with the forgotten password opens its own vault file', () async {
    final (a, rk) = await registered();
    a.vault.lock();
    await a.accounts.recover(
      address: address,
      email: email,
      recoveryKey: rk,
      newPassword: newPassword,
      deviceName: 'Office PC',
    );
    expect(a.vault.status, VaultStatus.unlocked);
    expect(a.vault.hosts.single.name, 'Database');
    expect(await a.opensWith(password), isFalse);
    expect(await a.opensWith(newPassword), isTrue);
  });

  test('a device whose vault locks while it waits for approval keeps its own vault', () async {
    await registered();
    final b = await Device('b').load();
    final ownPassword = testSecret();
    await b.vault.create(ownPassword);
    await b.vault.put(HostEntry(id: b.vault.newId(), name: 'Only here', host: 'lab.example.com', username: 'me'));
    final pending = (await b.accounts.signIn(address: address, email: email, password: password, deviceName: 'Phone'))!;
    server.devices[pending.pending.deviceId]!['status'] = 'active';

    // Locked, the approval is not collected: collecting would consume it
    // and, before, replaced the vault file with the account's empty vault.
    b.vault.lock();
    expect(await pending.collect(), isFalse);
    expect(b.vault.status, VaultStatus.locked);

    // Opened again, the approval is collected and the vaults compared.
    expect(await b.vault.unlock(ownPassword), isTrue);
    await expectLater(pending.collect(), throwsA(isA<DifferentVault>()));
    expect(b.vault.hosts.single.name, 'Only here');
    expect(b.vault.account == null, isTrue, reason: 'no account');
  });

  test('with two-factor sign-in on, signing in, a password change, and recovery need the code', () async {
    final (a, rk) = await registered();
    await a.accounts.startTwoFactor();
    await expectLater(a.accounts.confirmTwoFactor(otherCode(server.totpCode)), throwsA(isA<SyncFailure>()));
    await a.accounts.confirmTwoFactor(spaced(server.totpCode));
    expect(await a.accounts.twoFactorEnabled(), isTrue);

    final b = await Device('b').load();
    Future<PendingDevice?> signIn([String? code]) =>
        b.accounts.signIn(address: address, email: email, password: password, deviceName: 'Phone', totpCode: code);
    await expectLater(signIn(), throwsA(isA<TotpRequired>()));
    await expectLater(signIn(otherCode(server.totpCode)), throwsA(isA<WrongMasterPassword>()));
    expect(await signIn(server.totpCode), isNotNull, reason: 'pending approval, past both factors');

    await expectLater(
      a.accounts.changePassword(current: password, newPassword: newPassword),
      throwsA(isA<TotpRequired>()),
    );
    expect(await a.opensWith(password), isTrue, reason: 'nothing changed');
    await a.accounts.changePassword(current: password, newPassword: newPassword, totpCode: server.totpCode);
    expect(server.passwordChanges, 1);

    final c = await Device('c').load();
    Future<void> recover([String? code]) => c.accounts.recover(
      address: address,
      email: email,
      recoveryKey: rk,
      newPassword: password,
      deviceName: 'Laptop',
      totpCode: code,
    );
    await expectLater(recover(), throwsA(isA<TotpRequired>()));
    expect(c.vault.status, VaultStatus.missing);
    await recover(server.totpCode);
    expect(c.vault.status, VaultStatus.unlocked);

    await c.accounts.disableTwoFactor(server.totpCode);
    expect(await c.accounts.twoFactorEnabled(), isFalse);
  });

  final ownPassword = testSecret();

  Future<Device> withOwnVault() async {
    final b = await Device('b').load();
    await b.vault.create(ownPassword);
    return b;
  }

  Future<OtherVault> signInElsewhere(Device b) async {
    final pending = (await b.accounts.signIn(address: address, email: email, password: password, deviceName: 'Phone'))!;
    server.devices[pending.pending.deviceId]!['status'] = 'active';
    try {
      await pending.collect();
      fail('the vaults differ');
    } on DifferentVault catch (e) {
      pending.abandon();
      return e.choice!;
    }
  }

  test("a device's own entries join the account's vault, once each, and nothing there is replaced", () async {
    final (a, _) = await registered();
    final keyText = testSecret();
    const trusted = KnownHostEntry(id: 'kh-a', host: 'web', port: 22, keyType: 'ssh-ed25519', fingerprint: 'SHA256:A');
    final accountKey = KeyEntry(id: a.vault.newId(), name: 'Laptop', privateKey: keyText);
    final shared = a.vault.newId();
    await a.vault.putAll([
      accountKey,
      trusted,
      const PreferencesEntry(fontSize: 20),
      HostEntry(id: shared, name: 'Same id', host: 'one.example.com', username: 'ops'),
    ]);
    await a.engine.sync();

    final b = await withOwnVault();
    final sameKey = KeyEntry(id: b.vault.newId(), name: 'Laptop', privateKey: keyText);
    final sameHost = b.vault.newId();
    await b.vault.putAll([
      sameKey,
      const KnownHostEntry(id: 'kh-b', host: 'WEB', port: 22, keyType: 'ssh-ed25519', fingerprint: 'SHA256:B'),
      const PreferencesEntry(fontSize: 11),
      HostEntry(
        id: sameHost,
        name: 'Database',
        host: 'db.example.com',
        username: 'ops',
        createdAt: DateTime.utc(2026, 11, 3),
      ),
      HostEntry(id: shared, name: 'Same id', host: 'two.example.com', username: 'ops'),
      HostEntry(
        id: b.vault.newId(),
        name: 'Only here',
        host: 'lab.example.com',
        username: 'me',
        auth: HostAuth.key,
        keyId: sameKey.id,
        jumpHostId: shared,
        earlierJumpHostIds: [sameHost],
      ),
    ]);

    final result = await (await signInElsewhere(b)).bringEntries();
    expect(result, (added: 2, already: 4));
    expect(b.vault.vaultId, a.vault.vaultId);
    await b.engine.sync();
    expect(b.engine.problem, isNull);
    await a.engine.sync();
    for (final vault in [a.vault, b.vault]) {
      expect(vault.hosts.map((h) => h.host).toSet(), {
        'db.example.com',
        'one.example.com',
        'two.example.com',
        'lab.example.com',
      });
      expect(vault.hosts, hasLength(4));
      expect(vault.keys.single.id, accountKey.id);
      expect(vault.knownHosts.single.fingerprint, 'SHA256:A');
      expect(vault.preferences.fontSize, 20);
      final brought = vault.hosts.firstWhere((h) => h.name == 'Only here');
      expect(brought.keyId, accountKey.id);
      expect(brought.jumpHostIds.map((id) => vault.entry<HostEntry>(id)!.host), ['db.example.com', 'two.example.com']);
      expect(vault.entry<HostEntry>(shared)!.host, 'one.example.com');
    }
    expect(await b.opensWith(password), isTrue, reason: "the account's master password opens it now");
  });

  test("replacing this device's vault takes the account's, and a failure on the way keeps the old one", () async {
    await registered();
    final b = await withOwnVault();
    await b.vault.put(HostEntry(id: b.vault.newId(), name: 'Only here', host: 'lab.example.com', username: 'me'));
    final file = File('${dir.path}/b.json');
    final before = file.readAsStringSync();
    final ownId = b.vault.vaultId;
    final choice = await signInElsewhere(b);
    expect(file.readAsStringSync(), before, reason: 'nothing changed until the user chooses');

    final blocked = Directory('${file.path}.$pid.tmp')..createSync();
    await expectLater(choice.replaceVault(), throwsA(isA<FileSystemException>()));
    expect(file.readAsStringSync(), before);
    expect(b.vault.vaultId, ownId);
    expect(b.vault.hosts.single.name, 'Only here');
    expect(b.vault.account, isNull);
    blocked.deleteSync();

    await choice.replaceVault();
    expect(b.vault.hosts.single.name, 'Database');
    expect(await b.opensWith(password), isTrue);
  });

  test('leaving the choice removes the device from the account and keeps its vault', () async {
    await registered();
    final b = await withOwnVault();
    final choice = await signInElsewhere(b);
    await choice.abandon();
    expect(server.devices.values.firstWhere((d) => d['name'] == 'Phone')['status'], 'revoked');
    expect(b.vault.status, VaultStatus.unlocked);
    expect(b.vault.account, isNull);
    await expectLater(choice.bringEntries(), throwsStateError);
  });

  Future<Device> withADamagedEntry() async {
    final b = await withOwnVault();
    await b.vault.put(HostEntry(id: b.vault.newId(), name: 'Only here', host: 'lab.example.com', username: 'me'));
    final file = File('${dir.path}/b.json');
    final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final sound = (j['records'] as List).single as Map<String, dynamic>;
    (j['records'] as List).add({...sound, 'id': b.vault.newId()});
    file.writeAsStringSync(jsonEncode(j));
    b.vault.lock();
    await b.vault.load();
    return b;
  }

  test("an entry that cannot be read is never lost to joining the account's vault", () async {
    final (a, _) = await registered();
    final b = await withADamagedEntry();
    final file = File('${dir.path}/b.json');
    expect(b.vault.status, VaultStatus.locked);
    expect(await b.vault.unlock(ownPassword), isTrue);
    expect(b.vault.damaged, hasLength(1));
    final before = file.readAsStringSync();

    final choice = await signInElsewhere(b);
    expect(await choice.bringEntries().then((_) => 'joined', onError: (Object _) => 'refused'), 'refused');
    expect(file.readAsStringSync(), before);
    expect((b.vault.hosts.single.name, b.vault.damaged.length), ('Only here', 1));

    await choice.replaceVault();
    expect(b.vault.vaultId, a.vault.vaultId);
    expect(b.vault.damaged, isEmpty);
  });

  Future<void> untilTheSwitchIsBeingWritten(Device b, String ownId) async {
    while (b.vault.vaultId == ownId) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('leaving while the joined vault is being written does not take its key or sign the device out', () async {
    await registered();
    final b = await withOwnVault();
    final ownId = b.vault.vaultId;
    final choice = await signInElsewhere(b);
    final joining = choice.bringEntries();
    await untilTheSwitchIsBeingWritten(b, ownId);
    await choice.abandon();
    await joining;
    expect(server.devices.values.firstWhere((d) => d['name'] == 'Phone')['status'], 'active');
    await b.vault.put(HostEntry(id: b.vault.newId(), name: 'After', host: 'after.example.com', username: 'me'));
    await b.engine.sync();
    expect(b.engine.problem, isNull);
    expect(server.records, hasLength(2));
    expect(await b.opensWith(password), isTrue);
    expect(b.vault.hosts.map((h) => h.name), ['After', 'Database']);
  });

  for (final locks in [false, true]) {
    test(
      'leaving ${locks ? 'by a lock ' : ''}while a write that then fails signs the device out and keeps its vault',
      () async {
        await registered();
        final b = await withOwnVault();
        await b.vault.put(HostEntry(id: b.vault.newId(), name: 'Only here', host: 'lab.example.com', username: 'me'));
        final ownId = b.vault.vaultId;
        final choice = await signInElsewhere(b);
        final blocked = Directory('${dir.path}/b.json.$pid.tmp')..createSync();
        final joining = expectLater(choice.bringEntries(), throwsA(isA<FileSystemException>()));
        await untilTheSwitchIsBeingWritten(b, ownId);
        if (locks) b.vault.lock();
        await choice.abandon();
        await joining;
        blocked.deleteSync();
        expect(server.devices.values.firstWhere((d) => d['name'] == 'Phone')['status'], 'revoked');
        expect(b.vault.vaultId, ownId);
        if (locks) {
          expect(b.vault.status, VaultStatus.locked);
          expect(b.vault.hosts, isEmpty, reason: 'nothing readable stays behind the lock');
          expect(await b.vault.unlock(ownPassword), isTrue);
        }
        expect(b.vault.hosts.single.name, 'Only here');
        await b.vault.put(HostEntry(id: b.vault.newId(), name: 'After', host: 'after.example.com', username: 'me'));
        expect(b.vault.hosts, hasLength(2));
      },
    );
  }

  test('every other device is signed out in one action', () async {
    final (a, _) = await registered();
    final b = await secondDevice();
    await (await Device(
      'c',
    ).load()).accounts.signIn(address: address, email: email, password: password, deviceName: 'Waiting');
    await a.accounts.signOutOtherDevices();
    expect(
      {for (final d in server.devices.values) d['name']: d['status']},
      {'Office PC': 'active', 'Phone': 'revoked', 'Waiting': 'revoked'},
    );
    await b.engine.sync();
    expect(b.engine.problem, SyncProblem.signedOut);
  });

  test('a device holding another vault is refused before anything changes on the server', () async {
    final (_, rk) = await registered();
    final other = await Device('other').load();
    await other.vault.create(testSecret());
    final activeBefore = server.devices.values.where((d) => d['status'] == 'active').length;
    await expectLater(
      other.accounts.recover(
        address: address,
        email: email,
        recoveryKey: rk,
        newPassword: newPassword,
        deviceName: 'x',
      ),
      throwsA(isA<DifferentVault>()),
    );
    expect(server.devices.values.where((d) => d['status'] == 'active').length, activeBefore);
  });
}
