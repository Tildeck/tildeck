import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/recovery_key.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/teams/shared_team.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'teams_support.dart' show sharedHost;
import 'test_secrets.dart';

final _server = Platform.environment['TILDECK_TEST_RELAY_SERVER'];
final _invites = Platform.environment['TILDECK_TEST_TEAM_INVITES']?.split(',');

class _Person {
  _Person(this.email, this.folder) {
    folder.createSync();
    vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${folder.path}/vault.json'));
    engine = SyncEngine(
      vault: vault,
      changeDelay: const Duration(days: 1),
      activeInterval: const Duration(days: 1),
      interval: const Duration(days: 1),
    );
    teams = Teams(vault, engine);
  }

  final String email;
  final Directory folder;
  late final PersonalVault vault;
  late final SyncEngine engine;
  late final Teams teams;

  SharedTeam get team => teams.all.single;
  SharedVault get shared => team.vaults.values.single;
  Map<String, String> get hosts => {for (final host in shared.hosts) host.id: host.name};

  Future<void> register(String inviteCode) async {
    final password = testSecret();
    await vault.load();
    await vault.create(password);
    await AccountService(vault: vault, engine: engine).register(
      address: _server!,
      email: email,
      password: password,
      recoveryKey: RecoveryKeyCodec(vault.crypto).encode(Uint8List.fromList(testBytes(32))),
      locale: 'en',
      deviceName: 'Laptop',
      inviteCode: inviteCode,
    );
    await sync();
  }

  Future<void> sync() async {
    await engine.sync();
    await teams.idle;
    expect(engine.problem, isNull);
  }

  Future<void> close() async {
    await engine.idle;
    await teams.idle;
    teams.dispose();
    engine.dispose();
    vault.dispose();
  }
}

void main() {
  test(
    'two accounts share a vault through a real server, and one leaves it',
    () async {
      final dir = await Directory.systemTemp.createTemp('tildeck-teams');
      final dana = _Person('dana@example.com', Directory('${dir.path}/dana'));
      final noam = _Person('noam@example.com', Directory('${dir.path}/noam'));
      addTearDown(() async {
        await dana.close();
        await noam.close();
        await dir.delete(recursive: true);
      });
      await dana.register(_invites!.first);
      await noam.register(_invites!.last);

      final (web, db, later) = (VaultCrypto.newId(), VaultCrypto.newId(), VaultCrypto.newId());
      final team = await dana.teams.createTeam('Operations');
      final vault = await dana.teams.createSharedVault(team, 'Production');
      await dana.shared.put(sharedHost(web));
      await dana.sync();

      await dana.teams.invite(team, noam.email);
      await noam.sync();
      final invitation = noam.teams.received.single;
      final inviter = invitation.invitedBy;
      expect(
        noam.teams.securityNumberOf(inviter.accountId, (signing: inviter.signingKey, receiving: inviter.receivingKey)),
        dana.teams.ownSecurityNumber,
      );
      await noam.teams.accept(invitation, compared: true);
      await dana.sync();
      await dana.teams.addMember(dana.teams.sent.single, roles: {vault: TeamRole.editor}, compared: true);

      await noam.sync();
      expect((noam.team.team.name, noam.team.problem), ('Operations', null));
      expect((noam.shared.name, noam.shared.role), ('Production', TeamRole.editor));
      expect(noam.hosts, {web: 'Web'});
      await noam.shared.putAll([sharedHost(web, name: 'Renamed'), sharedHost(db)]);
      await noam.sync();
      await dana.sync();
      expect(dana.hosts, {web: 'Renamed', db: 'Web'});

      final member = noam.vault.account!;
      final account = dana.team.team.members.keys.singleWhere((id) => id != dana.teams.account);
      await dana.teams.setRole(team, vault, account, TeamRole.reader);
      await noam.sync();
      expect((noam.shared.role, noam.shared.generation), (TeamRole.reader, 2));
      expect(noam.hosts, {web: 'Renamed', db: 'Web'});

      await dana.teams.removeMember(team, account);
      await dana.shared.put(sharedHost(later));
      await dana.sync();
      expect(dana.shared.generation, 3);
      expect(dana.hosts.length, 3);
      await noam.sync();
      expect((noam.teams.teams.length, noam.teams.vaults.length), (0, 0));
      expect(noam.vault.account!.token, member.token);

      await dana.teams.deleteTeam(team);
      await dana.sync();
      expect(dana.teams.teams, isEmpty);
    },
    skip: _server == null || _invites == null ? 'needs the sync server that scripts/verify.sh starts' : null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
