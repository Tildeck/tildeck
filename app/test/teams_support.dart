import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/teams/shared_team.dart';
import 'package:tildeck/teams/team_crypto.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_sync_server.dart';
import 'fake_team_server.dart';
import 'test_secrets.dart';

const danaId = '1f0c2f56-7a55-4d0b-8f35-0a4f5d0c1a11',
    noamId = '2a9e3b77-10c4-4e8e-9d21-5b7c8e6f2b22',
    ruthId = '3c8d4a98-33d5-4f9a-a432-6c9d0f7a3c33';

final teamPassword = testSecret();

class TeamWorld {
  TeamWorld._(this.dir, this.crypto) : server = FakeTeamServer(TeamCrypto(crypto.sodium));

  static Future<TeamWorld> create() async {
    final dir = await Directory.systemTemp.createTemp('tildeck-teams');
    return TeamWorld._(dir, await VaultCrypto.load());
  }

  final Directory dir;
  final VaultCrypto crypto;
  final FakeTeamServer server;
  final _devices = <TeamDevice>[];

  Future<TeamDevice> person(String id, String name) async {
    server.accounts[id] = FakeAccount(id, '$name@example.test');
    final own = FakeSyncServer()
      ..accountId = id
      ..teams = server;
    final device = TeamDevice._(this, own, '$name@example.test', name);
    await device.vault.load();
    await device.vault.create(teamPassword);
    await device.signIn(own.tokenA);
    return device;
  }

  Future<TeamDevice> secondDeviceOf(TeamDevice first) async {
    final device = TeamDevice._(this, first.own, first.email, '${first.name}-2');
    await device.vault.load();
    final keys = await crypto.deriveKeys(teamPassword, first.vault.kdf);
    final key = crypto.unwrapVaultKey(keys.keyEncryptionKey, first.vault.wrapPw, first.vault.vaultId);
    keys.dispose();
    await device.vault.adopt(
      vaultId: first.vault.vaultId,
      kdf: first.vault.kdf,
      wrapPw: first.vault.wrapPw,
      vaultKey: key,
      account: device._account(first.own.tokenB),
    );
    await device.engine.idle;
    await device.sync();
    return device;
  }

  Future<void> close() async {
    if (!await dir.exists()) return;
    for (final device in _devices) {
      await device.engine.idle;
      await device.close();
    }
    await dir.delete(recursive: true);
  }
}

class TeamDevice {
  TeamDevice._(this.world, this.own, this.email, this.name) {
    world._devices.add(this);
    _open();
  }

  final TeamWorld world;
  final FakeSyncServer own;
  final String email;
  final String name;
  late PersonalVault vault;
  late SyncEngine engine;
  late Teams teams;

  Directory get folder => Directory('${world.dir.path}/$name');
  Directory get teamsFolder => Directory('${folder.path}/teams');

  void _open() {
    folder.createSync();
    vault = PersonalVault(
      crypto: Future.value(world.crypto),
      resolveFile: () async => File('${folder.path}/vault.json'),
    );
    engine = SyncEngine(
      vault: vault,
      serverFor: (address) => SyncServer(address, client: own.client),
      changeDelay: const Duration(days: 1),
      activeInterval: const Duration(days: 1),
      interval: const Duration(days: 1),
    );
    teams = Teams(vault, engine);
  }

  SyncAccount _account(String token) => SyncAccount(
    server: 'https://sync.example.test',
    email: email,
    deviceId: 'device-$name',
    deviceName: name,
    token: token,
  );

  Future<void> signIn(String token) => vault.setAccount(_account(token));

  Future<void> sync() async {
    await engine.sync();
    await teams.idle;
  }

  Future<void> close() async {
    await teams.idle;
    teams.dispose();
    engine.dispose();
    vault.dispose();
  }

  Future<void> unlock() async {
    await vault.unlock(teamPassword);
    await teams.idle;
  }

  Future<PersonalVault> handOver() async {
    await engine.idle;
    await vault.flush();
    await close();
    world._devices.remove(this);
    final next = PersonalVault(
      crypto: Future.value(world.crypto),
      resolveFile: () async => File('${folder.path}/vault.json'),
    );
    await next.load();
    await next.unlock(teamPassword);
    return next;
  }

  Future<void> restart() async {
    await engine.idle;
    await vault.flush();
    await close();
    _open();
    await vault.load();
    await unlock();
    await engine.idle;
  }

  SharedTeam get team => teams.all.single;
  SharedVault get shared => team.vaults.values.single;

  Map<String, String> get hosts => {for (final host in shared.hosts) host.id: host.name};

  Future<String> createTeam() async {
    final id = await teams.createTeam('Operations');
    await teams.createSharedVault(id, 'Production');
    return id;
  }

  Future<void> add(TeamDevice other, TeamRole role) async {
    await teams.invite(team.id, other.email);
    await other.sync();
    await other.teams.accept(other.teams.received.single, compared: true);
    await sync();
    await teams.addMember(
      teams.sent.firstWhere((one) => one.email == other.email),
      roles: {shared.vaultId: role},
      compared: true,
    );
    await other.sync();
  }
}

HostEntry sharedHost(String id, {String name = 'Web'}) =>
    HostEntry(id: id, name: name, host: '$id.example.com', username: 'deploy');

Matcher stops(TeamStop why) => throwsA(isA<TeamActionStopped>().having((e) => e.why, 'why', why));
