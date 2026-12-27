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

Matcher failsWith(String code) => throwsA(isA<SyncFailure>().having((e) => e.code, 'code', code));

late Directory dir;
late FakeSyncServer server;
final devices = <Device>[];

class Device {
  Device(this.name)
    : vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name.json')) {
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
  final PersonalVault vault;
  late final SyncEngine engine;
  late final AccountService accounts;

  Future<Device> load() async {
    await vault.load();
    return this;
  }

  Future<bool> twoFactorOn() async {
    await engine.loadDetails();
    return engine.details!.twoFactorOn;
  }

  PersonalVault handOver() {
    engine.dispose();
    devices.remove(this);
    return vault;
  }

  Future<bool> opensWith(String secret) async {
    vault.lock();
    final reopened = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name.json'));
    await reopened.load();
    final ok = await reopened.unlock(secret);
    if (ok) await vault.unlock(secret);
    return ok;
  }
}

Future<void> untilTrue(bool Function() done) async {
  final giveUp = DateTime.now().add(const Duration(seconds: 20));
  while (!done()) {
    expect(DateTime.now().isBefore(giveUp), isTrue, reason: 'took too long');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<bool> neverAsked(DateTime _) => fail('the account is not being deleted');

Future<(Device, String)> registered({String name = 'a'}) async {
  final a = await Device(name).load();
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

Future<Device> secondDevice({String name = 'b'}) async {
  final b = await Device(name).load();
  final pending = (await b.accounts.signIn(address: address, email: email, password: password, deviceName: 'Phone'))!;
  server.devices[pending.pending.deviceId]!['status'] = 'active';
  expect(await pending.collect(), isTrue);
  await b.engine.sync();
  return b;
}

void useFakeServerForEachTest() {
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-account');
    server = FakeSyncServer();
  });
  tearDown(() async {
    for (final d in devices) {
      await d.engine.sync();
      await d.vault.flush();
      d.engine.dispose();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });
}
