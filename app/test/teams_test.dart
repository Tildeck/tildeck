import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/teams/shared_team.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/team_store.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck_api/api.dart' show TeamPersonStateEnum;

import 'fake_team_server.dart';
import 'teams_support.dart';

void main() {
  late TeamWorld world;
  late TeamDevice dana, noam;

  setUp(() async {
    world = await TeamWorld.create();
    (dana, noam) = (await world.person(danaId, 'dana'), await world.person(noamId, 'noam'));
  });

  tearDown(() => world.close());

  test('a team, a shared vault, an invitation, and a host that goes both ways', () async {
    final id = await dana.createTeam();
    expect((dana.shared.name, dana.shared.role), ('Production', TeamRole.manager));
    await dana.shared.put(sharedHost('web'));
    await dana.teams.invite(id, noam.email);
    await noam.sync();
    final invitation = noam.teams.received.single;
    expect((invitation.teamName, invitation.invitedBy.email), ('Operations', dana.email));
    final inviter = invitation.invitedBy;
    expect(
      noam.teams.securityNumberOf(inviter.accountId, (signing: inviter.signingKey, receiving: inviter.receivingKey)),
      dana.teams.ownSecurityNumber,
    );
    await noam.teams.accept(invitation, compared: true);
    expect(noam.teams.teams, isEmpty);

    await dana.sync();
    await dana.teams.addMember(dana.teams.sent.single, roles: {dana.shared.vaultId: TeamRole.editor}, compared: false);
    await noam.sync();
    expect((noam.team.problem, noam.team.team.name, noam.shared.name), (null, 'Operations', 'Production'));
    expect(noam.shared.role, TeamRole.editor);
    expect(noam.hosts, {'web': 'Web'});
    await noam.shared.putAll([sharedHost('web', name: 'Renamed'), sharedHost('db')]);
    await noam.sync();
    await dana.sync();
    expect(dana.hosts, {'web': 'Renamed', 'db': 'Web'});
    expect(noam.teams.contact(danaId)!.compared, isTrue);
    expect(dana.teams.contact(noamId)!.compared, isFalse);
    expect(dana.team.rolesToGive, isEmpty);
    expect(noam.vault.hosts, isEmpty);
  });

  test('opens after a restart without the server, and a second device gets the same', () async {
    await dana.createTeam();
    await dana.shared.put(sharedHost('web'));
    await dana.sync();
    final second = await world.secondDeviceOf(dana);
    expect(second.hosts, {'web': 'Web'});

    dana.own.offline = true;
    await dana.shared.put(sharedHost('later'));
    await dana.restart();
    expect(dana.shared.name, 'Production');
    expect(dana.hosts, {'web': 'Web', 'later': 'Web'});
    dana.vault.lock();
    expect(dana.teams.vaults, isEmpty);
    await dana.unlock();
    dana.own.offline = false;
    await dana.sync();
    await second.sync();
    expect(second.hosts, {'web': 'Web', 'later': 'Web'});
  });

  group('someone who loses access', () {
    test('is removed: the vault gets a new key, and their copy is deleted', () async {
      final id = await dana.createTeam();
      await dana.shared.put(sharedHost('web'));
      await dana.add(noam, TeamRole.editor);
      final file = noam.shared.file, vaultId = dana.shared.vaultId;
      await noam.shared.put(sharedHost('not sent'));

      await dana.teams.removeMember(id, noamId);
      expect(dana.shared.generation, 2);
      expect(dana.hosts, {'web': 'Web'});
      expect(dana.team.team.members.keys, [danaId]);
      expect(world.server.teams[id]!.notices, isEmpty);
      await dana.shared.put(sharedHost('secret'));
      await dana.sync();
      expect(world.server.teams[id]!.vaults[vaultId]!.sealedKeys.keys, [danaId]);

      await noam.sync();
      expect((noam.teams.teams.length, noam.teams.vaults.length, file.existsSync()), (0, 0, false));
      expect({for (final one in noam.teams.ended) one.why}, contains(EndOfAccess.takenOffTeam));
      await noam.restart();
      expect(noam.teams.teams, isEmpty);
    });

    test('becomes a reader: changes that were not sent are dropped and counted', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      await noam.shared.put(sharedHost('not sent'));
      await dana.teams.setRole(id, dana.shared.vaultId, noamId, TeamRole.reader);
      await noam.sync();
      expect((noam.shared.role, noam.shared.generation), (TeamRole.reader, 2));
      expect((noam.hosts.length, noam.shared.droppedChanges), (0, 1));
      expect(() => noam.shared.put(sharedHost('web')), throwsStateError);

      await dana.teams.setRole(id, dana.shared.vaultId, noamId, TeamRole.editor);
      await noam.sync();
      expect((noam.shared.role, noam.shared.generation), (TeamRole.editor, 2));
    });

    test('and a change that another member made meanwhile is in the new generation', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      await noam.shared.put(sharedHost('meanwhile'));
      var raced = false;
      world.server.before = (call) {
        if (call != 'PUT vault key' || raced) return;
        raced = true;
        final vault = world.server.teams[id]!.vaults.values.single;
        vault.revision++;
      };
      await dana.teams.setRole(id, dana.shared.vaultId, noamId, null);
      expect((raced, dana.shared.generation), (true, 2));
    });

    test('leaves: the records about the team go, and the others are told', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final second = await world.secondDeviceOf(noam);
      expect(second.teams.teams, hasLength(1));
      await noam.teams.leave(id);
      expect((noam.teams.all.length, noam.vault.joinedTeams.length), (0, 0));
      await noam.sync();
      await second.sync();
      expect((second.teams.all.length, second.teamsFolder.listSync().length), (0, 1));
      await dana.sync();
      expect(dana.team.person(noamId)!.state, TeamPersonStateEnum.left);
      await dana.teams.removeMember(id, noamId);
      expect(dana.shared.generation, 2);
    });

    test('the only owner cannot leave', () async {
      final id = await dana.createTeam();
      await expectLater(dana.teams.leave(id), throwsA(isA<BrokenTeamList>()));
      expect(dana.teams.teams, hasLength(1));
    });
  });

  group('an owner', () {
    test('can make another one, who then takes over', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      await dana.teams.makeOwner(id, noamId);
      await noam.sync();
      expect((noam.team.isOwner, noam.shared.role), (true, TeamRole.manager));
      await noam.teams.renameTeam(id, 'Theirs');
      await dana.teams.renameTeam(id, 'Ours');
      expect(dana.team.team.name, 'Ours');
      await noam.sync();
      expect((noam.team.team.name, noam.team.problem), ('Ours', null));
      await dana.teams.leave(id);
      await noam.teams.removeMember(id, danaId);
      expect(noam.team.team.members.keys, [noamId]);
    });

    test('deletes a vault and the team', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      await dana.teams.deleteSharedVault(id, dana.shared.vaultId);
      expect(dana.team.vaults, isEmpty);
      await noam.sync();
      expect((noam.team.vaults.length, noam.teams.ended.single.why), (0, EndOfAccess.vaultDeleted));
      await dana.teams.deleteTeam(id);
      await noam.sync();
      expect((noam.teams.teams.length, noam.teams.ended.last.why), (0, EndOfAccess.teamDeleted));
    });
  });

  group('when an answer is lost', () {
    test('creating a team is not done twice, and the team is found', () async {
      world.server.losesAnswersOf.add('POST teams');
      await expectLater(dana.teams.createTeam('Operations'), throwsA(isA<SyncFailure>()));
      await dana.sync();
      expect(dana.teams.teams, hasLength(1));
    });

    test('adding a member goes on with the roles that remain', () async {
      final id = await dana.createTeam();
      final staging = await dana.teams.createSharedVault(id, 'Staging');
      final production = dana.team.vaults.keys.firstWhere((vault) => vault != staging);
      await dana.teams.invite(id, noam.email);
      await noam.sync();
      await noam.teams.accept(noam.teams.received.single, compared: false);
      await dana.sync();
      var events = 0;
      world.server.before = (call) {
        if (call == 'POST events' && ++events == 2) world.server.losesAnswersOf.add(call);
      };
      final roles = {production: TeamRole.editor, staging: TeamRole.reader};
      final adding = dana.teams.addMember(dana.teams.sent.single, roles: roles, compared: false);
      await expectLater(adding, throwsA(anything));
      await dana.restart();
      await dana.sync();
      expect(dana.team.rolesToGive[noamId], roles);
      await dana.teams.giveChosenRoles(id, noamId);
      expect(dana.team.rolesToGive, isEmpty);
      await noam.sync();
      expect(
        {for (final shared in noam.teams.vaults) shared.name: shared.role},
        {'Production': TeamRole.editor, 'Staging': TeamRole.reader},
      );
    });
  });

  test('an acceptance is sent only after the server has the record that allows it', () async {
    final id = await dana.createTeam();
    await dana.teams.invite(id, noam.email);
    await noam.sync();
    final invitation = noam.teams.received.single;
    noam.own.refuse = 'email_not_verified';
    await expectLater(noam.teams.accept(invitation, compared: false), stops(TeamStop.notStored));
    expect(world.server.calls, isNot(contains('POST accept')));
    expect(noam.vault.joinedTeams, isEmpty);
  });

  group('a server that lies', () {
    test('cannot place someone in a team that they did not accept', () async {
      await dana.createTeam();
      world.server.teams.values.single.members[noamId] = null;
      await noam.vault.put(
        JoinedTeamEntry(
          id: 'other',
          ownAccount: noamId,
          team: 'another team',
          addedBy: danaId,
          addedByKeys: dana.vault.memberKeys.public,
        ),
      );
      await noam.sync();
      expect((noam.teams.all.length, noam.teams.unopened.length), (0, 0));
    });

    test('cannot have someone else add them', () async {
      final ruth = await world.person(ruthId, 'ruth');
      final id = await dana.createTeam();
      await dana.add(ruth, TeamRole.editor);
      await noam.vault.put(
        JoinedTeamEntry(
          id: 'accepted',
          ownAccount: noamId,
          team: id,
          addedBy: ruthId,
          addedByKeys: ruth.vault.memberKeys.public,
        ),
      );
      await dana.add(noam, TeamRole.editor);
      expect(noam.team.problem, isNull);
      for (final entry in [...noam.vault.joinedTeams]) {
        if (entry.id != 'accepted') await noam.vault.delete(entry.id);
      }
      await noam.sync();
      expect(noam.team.problem, TeamProblem.addedBySomeoneElse);
    });

    test('cannot show other keys for someone the user knows', () async {
      final id = await dana.createTeam();
      await noam.vault.put(
        TeamContactEntry(
          id: 'known',
          ownAccount: noamId,
          account: danaId,
          address: dana.email,
          keys: noam.vault.memberKeys.public,
          compared: true,
        ),
      );
      await dana.teams.invite(id, noam.email);
      await noam.sync();
      final accepting = noam.teams.accept(noam.teams.received.single, compared: false);
      await expectLater(accepting, stops(TeamStop.otherKeysOfMember));
    });

    test('cannot change an entry or say that someone else wrote it', () async {
      await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      await dana.shared.putAll([sharedHost('web'), sharedHost('db')]);
      await dana.sync();
      world.server.servesInstead = (record) => record['id'] == 'web' ? {...record, 'author': noamId} : record;
      await noam.sync();
      expect(noam.hosts, {'db': 'Web'});
      expect(noam.shared.refused, {'web'});
      world.server.servesInstead = null;
      await dana.shared.put(sharedHost('web', name: 'Next'));
      await dana.sync();
      await noam.sync();
      expect((noam.hosts['web'], noam.shared.refused.length), ('Next', 0));
    });

    test('and an entry that does not open is left out of a new key only when the user says so', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      await dana.shared.putAll([sharedHost('web'), sharedHost('db')]);
      await dana.sync();
      world.server.servesInstead = (record) => record['id'] == 'web' ? {...record, 'author': noamId} : record;
      final vaultId = dana.shared.vaultId;
      await expectLater(
        dana.teams.setRole(id, vaultId, noamId, null),
        throwsA(isA<EntriesWouldBeLeftOut>().having((e) => e.count, 'count', 1)),
      );
      await dana.teams.setRole(id, vaultId, noamId, null, losses: {vaultId: 1});
      expect(dana.shared.generation, 2);
      expect(dana.hosts, {'web': 'Web', 'db': 'Web'});
      expect(dana.shared.kept.single.id, 'web');
    });
  });

  group('a server that went back', () {
    test('stops the team until the user goes on, and nothing is sent meanwhile', () async {
      final id = await dana.createTeam();
      await dana.shared.put(sharedHost('web'));
      await dana.sync();
      final backup = world.server.backup();
      await dana.shared.putAll([sharedHost('web', name: 'Newer'), sharedHost('since')]);
      await dana.teams.renameTeam(id, 'Renamed');
      world.server.restore(backup);

      await dana.sync();
      expect(dana.team.problem, TeamProblem.serverWentBack);
      await dana.shared.put(sharedHost('waiting'));
      await dana.sync();
      expect(world.server.teams[id]!.vaults.values.single.records, hasLength(2));
      await expectLater(dana.teams.renameTeam(id, 'Other'), stops(TeamStop.teamStopped));

      final restored = (await dana.teams.readRestoredTeam(id))!;
      expect(dana.team.log.events.length - restored.commonEvents, 1);
      expect(restored.accessAgain, isEmpty);
      await dana.teams.goOnAfterRestore(id, restored);
      expect((dana.team.problem, dana.team.team.name), (null, 'Operations'));
      expect(dana.hosts, {'web': 'Newer', 'since': 'Web', 'waiting': 'Web'});
      expect(
        {for (final kept in dana.shared.kept) kept.id: kept.newerHere},
        {'web': true, 'since': true, 'waiting': true},
      );
      await dana.shared.sendKept(['web', 'since', 'waiting']);
      await dana.sync();
      expect(dana.shared.waitingChanges, 0);
      expect(world.server.teams[id]!.vaults.values.single.records, hasLength(4));
      await dana.restart();
      expect(dana.team.problem, isNull);
    });

    test('sends nothing under a key that someone who was removed has', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final backup = world.server.backup();
      await dana.teams.removeMember(id, noamId);
      world.server.restore(backup);
      await dana.sync();
      final restored = (await dana.teams.readRestoredTeam(id))!;
      final vaultId = dana.shared.vaultId;
      expect(restored.accessAgain, {
        noamId: {vaultId},
      });
      await dana.teams.goOnAfterRestore(id, restored);
      expect(dana.team.removedPeopleWithKeyOf(vaultId), {noamId});
      await dana.shared.put(sharedHost('changed after the removal'));
      await dana.sync();
      expect(world.server.teams[id]!.vaults.values.single.records, hasLength(1));
      await dana.restart();
      await dana.sync();
      expect(world.server.teams[id]!.vaults.values.single.records, hasLength(1));

      await dana.teams.removeMember(id, noamId);
      expect(dana.team.removedPeopleWithKeyOf(vaultId), isEmpty);
      expect(world.server.teams[id]!.vaults.values.single.records, hasLength(2));
    });

    test('and the user can let someone stay', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final backup = world.server.backup();
      await dana.teams.removeMember(id, noamId);
      world.server.restore(backup);
      await dana.sync();
      await dana.teams.goOnAfterRestore(id, (await dana.teams.readRestoredTeam(id))!);
      await dana.shared.put(sharedHost('web'));
      await dana.teams.letStay(id, dana.shared.vaultId, {noamId});
      expect(world.server.teams[id]!.vaults.values.single.records, hasLength(2));
    });
  });

  group('after a restore', () {
    Future<void> goOn(TeamDevice device, String id) async {
      await device.sync();
      expect(device.teams.team(id)!.problem, TeamProblem.serverWentBack);
      await device.teams.goOnAfterRestore(id, (await device.teams.readRestoredTeam(id))!);
    }

    test('a vault that is newer than the backup keeps its role here, so its entries can be copied', () async {
      final id = await dana.createTeam(), backup = world.server.backup();
      final staging = await dana.teams.createSharedVault(id, 'Staging');
      await dana.team.vaults[staging]!.put(sharedHost('web'));
      world.server.restore(backup);
      await goOn(dana, id);
      expect(dana.team.vaultProblems, {staging: SharedVaultProblem.notOnServer});
      expect((dana.team.vaults[staging]!.takesChanges, dana.team.vaults[staging]!.hosts.length), (true, 1));
      await dana.restart();
      expect((dana.team.vaults[staging]!.takesChanges, dana.team.vaults[staging]!.hosts.length), (true, 1));
    });

    test('letting someone stay counts for one vault, and the next restore asks again', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final first = dana.shared.vaultId;
      final second = await dana.teams.createSharedVault(id, 'Staging', roles: {noamId: TeamRole.editor});
      final backup = world.server.backup();
      await dana.teams.removeMember(id, noamId);
      world.server.restore(backup);
      await goOn(dana, id);
      await dana.teams.letStay(id, first, {noamId});
      expect(
        [dana.team.removedPeopleWithKeyOf(first), dana.team.removedPeopleWithKeyOf(second)],
        [
          <String>{},
          {noamId},
        ],
      );
      await dana.restart();
      expect(dana.team.removedPeopleWithKeyOf(first), isEmpty);
      await dana.sync();
      final later = world.server.backup();
      await dana.teams.removeMember(id, noamId);
      world.server.restore(later);
      await goOn(dana, id);
      expect(
        [dana.team.removedPeopleWithKeyOf(first), dana.team.removedPeopleWithKeyOf(second)],
        [
          {noamId},
          {noamId},
        ],
      );
    });

    test('someone who is added again later has the key by right', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      await dana.teams.removeMember(id, noamId);
      await noam.sync();
      world.server.restore(world.server.backup());
      await goOn(dana, id);
      await dana.add(noam, TeamRole.editor);
      expect(dana.team.removedPeopleWithKeyOf(dana.shared.vaultId), isEmpty);
      await dana.shared.put(sharedHost('web'));
      await dana.sync();
      await noam.sync();
      expect(noam.hosts, {'web': 'Web'});
    });

    test('someone removed and added again while this device was away has the key by right', () async {
      final ruth = await world.person(ruthId, 'ruth');
      final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
      await dana.add(noam, TeamRole.manager);
      await dana.add(ruth, TeamRole.editor);
      await dana.teams.makeOwner(id, noamId);
      await noam.sync();
      final backup = world.server.backup();
      await dana.teams.setRole(id, vaultId, ruthId, null);
      world.server.restore(backup);
      await goOn(dana, id);
      expect(dana.team.removedPeopleWithKeyOf(vaultId), {ruthId});
      await dana.shared.put(sharedHost('web'));
      await goOn(noam, id);
      await noam.teams.setRole(id, vaultId, ruthId, null);
      await noam.teams.setRole(id, vaultId, ruthId, TeamRole.editor);
      await dana.sync();
      expect([dana.shared.waitingChanges, dana.team.removedPeopleWithKeyOf(vaultId)], [0, <String>{}]);
    });

    test('nothing is sent until everyone who was removed has lost the key again', () async {
      final ruth = await world.person(ruthId, 'ruth');
      final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
      await dana.add(noam, TeamRole.editor);
      await dana.add(ruth, TeamRole.editor);
      final backup = world.server.backup();
      await dana.teams.removeMember(id, noamId);
      await dana.teams.removeMember(id, ruthId);
      world.server.restore(backup);
      await goOn(dana, id);
      await dana.shared.put(sharedHost('web'));
      await dana.teams.removeMember(id, noamId);
      expect(
        [dana.shared.waitingChanges, dana.team.removedPeopleWithKeyOf(vaultId)],
        [
          1,
          {ruthId},
        ],
      );
      await dana.restart();
      await dana.sync();
      expect(dana.shared.waitingChanges, 1);
      await dana.teams.removeMember(id, ruthId);
      expect([dana.shared.waitingChanges, dana.team.removedPeopleWithKeyOf(vaultId)], [0, <String>{}]);
    });

    test('of a time before the user was invited back, the copies stay until the user removes them', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      await dana.teams.removeMember(id, noamId);
      await noam.sync();
      final backup = world.server.backup();
      await dana.add(noam, TeamRole.editor);
      await noam.shared.put(sharedHost('web'));
      await noam.sync();
      final vaultId = noam.shared.vaultId;
      world.server.restore(backup);
      await goOn(noam, id);
      await noam.restart();
      await noam.sync();
      expect(noam.teams.teams.single.vaultProblems, {vaultId: SharedVaultProblem.notOnServer});
      expect((noam.hosts.length, noam.shared.takesChanges), (1, true));
      await goOn(dana, id);
      await dana.teams.renameTeam(id, 'Renamed');
      await noam.sync();
      expect(noam.hosts, {'web': 'Web'});
      await noam.teams.removeVaultFromDevice(id, vaultId);
      expect(noam.teams.teams, isEmpty);
    });

    test('of a deleted team, everyone in it has access again', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      final vaultId = dana.shared.vaultId, backup = world.server.backup();
      await dana.teams.deleteTeam(id);
      world.server.restore(backup);
      await dana.sync();
      final restored = (await dana.teams.readRestoredTeam(id))!;
      expect(
        [restored.accessAgain, restored.ownersAgain],
        [
          {
            danaId: {vaultId},
            noamId: {vaultId},
          },
          {danaId},
        ],
      );
    });

    test('is noticed also after a sign-in with another address than the server named last', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final backup = world.server.backup();
      await dana.teams.removeMember(id, noamId);
      world.server.restore(backup);
      dana.own.account = {'email': 'other@example.test'};
      await dana.engine.loadDetails();
      expect(dana.vault.account!.email, 'other@example.test');
      await dana.vault.setAccount(null);
      await dana.signIn(dana.own.tokenA);
      await dana.sync();
      expect(dana.team.problem, TeamProblem.serverWentBack);
      expect(dana.team.team.members.keys, isNot(contains(noamId)));
    });

    test('a deleted vault that is back does not make anyone someone who was removed', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final vaultId = dana.shared.vaultId, backup = world.server.backup();
      await dana.teams.deleteSharedVault(id, vaultId);
      world.server.restore(backup);
      await goOn(dana, id);
      expect([dana.shared.vaultId, dana.team.removedPeopleWithKeyOf(vaultId)], [vaultId, <String>{}]);
    });

    test('a deleted team that is back is shown, and one that stays deleted is not', () async {
      final id = await dana.createTeam(), backup = world.server.backup();
      await dana.shared.put(sharedHost('web'));
      await dana.sync();
      await dana.teams.deleteTeam(id);
      world.server.restore(world.server.backup());
      await dana.sync();
      expect((dana.teams.teams.length, dana.teams.state), (0, TeamsState.on));
      world.server.restore(backup);
      await dana.sync();
      expect(dana.teams.teams.single.problem, TeamProblem.serverWentBack);
      await goOn(dana, id);
      expect((dana.team.isOver, dana.shared.name), (false, 'Production'));
    });

    test('a copy of a team that was deleted meanwhile stays until the user removes it', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.editor);
      final vaultId = dana.shared.vaultId;
      await dana.teams.deleteTeam(id);
      world.server.restore(world.server.backup());
      await goOn(noam, id);
      final team = noam.teams.teams.single;
      expect((team.isOver, team.vaultProblems[vaultId]), (true, SharedVaultProblem.notOnServer));
      await noam.restart();
      await noam.sync();
      expect(noam.team.vaultProblems, {vaultId: SharedVaultProblem.notOnServer});
      await noam.teams.removeVaultFromDevice(id, vaultId);
      expect(noam.teams.teams, isEmpty);
    });

    test('an interrupted start with another key of the same generation loses no entry', () async {
      final ruth = await world.person(ruthId, 'ruth');
      final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
      await dana.add(noam, TeamRole.manager);
      await dana.add(ruth, TeamRole.editor);
      final backup = world.server.backup();
      await dana.teams.setRole(id, vaultId, ruthId, null);
      await dana.shared.put(sharedHost('since'));
      await dana.sync();
      await noam.sync();
      world.server.restore(backup);
      await goOn(noam, id);
      await noam.teams.setRole(id, vaultId, ruthId, null);
      expect((noam.shared.generation, dana.shared.generation), (2, 2));

      await dana.sync();
      final restored = (await dana.teams.readRestoredTeam(id))!;
      world.server.before = (call) {
        if (call == 'GET vault records') throw ClientException('no answer');
      };
      await expectLater(dana.teams.goOnAfterRestore(id, restored), throwsA(isA<SyncFailure>()));
      await expectLater(dana.teams.replaceKey(id, vaultId), stops(TeamStop.vaultNotOpen));
      world.server.before = null;
      await dana.restart();
      expect(dana.hosts, {'since': 'Web'});
      await dana.sync();
      expect(dana.shared.kept.single.id, 'since');
      expect(dana.team.vaultProblems, isEmpty);
    });
  });

  test('a list of teams that could not be written is written at the next sync', () async {
    await dana.createTeam();
    await dana.add(noam, TeamRole.editor);
    final list = File('${noam.teamsFolder.path}/teams.json');
    list.deleteSync();
    final obstacle = Directory(list.path)..createSync();
    File('${obstacle.path}/file').createSync();
    await dana.teams.renameTeam(dana.team.id, 'Renamed');
    await noam.sync();
    expect(list.existsSync(), isFalse);
    obstacle.deleteSync(recursive: true);
    await noam.sync();
    expect(list.existsSync(), isTrue);
    await noam.shared.put(sharedHost('unsent'));
    world.server.before = (_) => throw ClientException('no answer');
    await noam.restart();
    expect(noam.hosts, {'unsent': 'Web'});
  });

  test('an answer about another account deletes nothing until the user says so', () async {
    await dana.createTeam();
    await dana.shared.put(sharedHost('web'));
    await dana.sync();
    final account = world.server.accounts[danaId]!;
    world.server.accounts[danaId] = FakeAccount(ruthId, account.email)..keys = account.keys;
    await dana.restart();
    await dana.sync();
    expect(
      [dana.teams.state, dana.hosts],
      [
        TeamsState.otherAccountOnServer,
        {'web': 'Web'},
      ],
    );
    await dana.teams.removeCopiesOfOtherAccount();
    expect((dana.teams.state, dana.teams.all.length), (TeamsState.on, 0));
    expect(await dana.teams.hasCopies, isFalse);
  });

  test('copies that cannot be read are left alone', () async {
    await dana.createTeam();
    await dana.shared.put(sharedHost('web'));
    await dana.sync();
    final list = File('${dana.teamsFolder.path}/teams.json'), readable = list.readAsStringSync();
    for (final unreadable in ['{"format": 2}', readable.substring(0, 80)]) {
      list.writeAsStringSync(unreadable);
      await dana.restart();
      await dana.sync();
      expect((dana.teams.state, dana.teams.all.length), (TeamsState.unreadable, 0));
      expect((list.readAsStringSync(), await dana.teams.hasCopies), (unreadable, true));
    }
    list.writeAsStringSync(readable);
    await dana.sync();
    expect(
      [dana.teams.state, dana.hosts],
      [
        TeamsState.on,
        {'web': 'Web'},
      ],
    );
  });

  test('a lock at any moment of a sync loses no change', () async {
    final id = await dana.createTeam();
    await dana.teams.createSharedVault(id, 'Staging');
    await dana.sync();
    var added = 0;
    for (var stopAt = 1, calls = stopAt; calls >= stopAt; stopAt++) {
      for (final shared in dana.team.vaults.values) {
        await shared.put(sharedHost('host-${added++}'));
      }
      calls = 0;
      world.server.before = (_) {
        if (++calls == stopAt) dana.vault.lock();
      };
      await dana.sync();
      world.server.before = null;
      await dana.restart();
      expect(dana.team.vaults.values.fold(0, (sum, shared) => sum + shared.hosts.length), added);
      await dana.sync();
    }
    expect(dana.team.vaults.values.map((shared) => shared.waitingChanges), [0, 0]);
  });

  test('a lock while the copies of one team are deleted leaves the other teams alone', () async {
    final first = await dana.createTeam();
    final second = await dana.teams.createTeam('Second');
    await dana.teams.createSharedVault(second, 'Staging');
    await dana.teams.team(second)!.vaults.values.single.put(sharedHost('web'));
    await dana.sync();
    await dana.vault.delete(dana.vault.joinedTeams.firstWhere((entry) => entry.team == first).id);
    final copy = dana.teams.team(first)!.vaults.values.single;
    copy.addListener(() {
      if (copy.isDeletedFromDevice) dana.vault.lock();
    });
    await dana.sync();
    expect(dana.vault.status, VaultStatus.locked);
    await dana.restart();
    expect((dana.team.id, dana.hosts.length), (second, 1));
  });

  test('a manager who gave a key that does not open can be removed, and the entries are sent again', () async {
    final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
    await dana.shared.put(sharedHost('web'));
    await dana.sync();
    await dana.add(noam, TeamRole.manager);
    final onServer = world.server.teams[id]!.vaults[vaultId]!, earlierKey = onServer.sealedKeys[danaId]!;
    await noam.teams.replaceKey(id, vaultId);
    onServer.sealedKeys[danaId] = earlierKey;
    await dana.sync();
    expect(
      [dana.team.vaultProblems[vaultId], dana.hosts],
      [
        SharedVaultProblem.otherKey,
        {'web': 'Web'},
      ],
    );
    await expectLater(
      dana.teams.removeMember(id, noamId),
      throwsA(isA<EntriesWouldBeLeftOut>().having((e) => e.count, 'count', 2)),
    );
    await dana.teams.removeMember(id, noamId, losses: {vaultId: 2});
    expect(
      [dana.team.team.members.keys, dana.shared.generation],
      [
        [danaId],
        3,
      ],
    );
    expect(dana.team.vaultProblems, isEmpty);
    await dana.shared.sendKept([for (final kept in dana.shared.kept) kept.id]);
    await dana.sync();
    final second = await world.secondDeviceOf(dana);
    expect(
      [second.shared.name, second.hosts],
      [
        'Production',
        {'web': 'Web'},
      ],
    );
  });

  test('agreeing to leave out the entries of one vault says nothing about another', () async {
    final id = await dana.createTeam();
    await dana.add(noam, TeamRole.editor);
    final first = dana.shared.vaultId;
    final second = await dana.teams.createSharedVault(id, 'Staging', roles: {noamId: TeamRole.editor});
    for (final shared in dana.team.vaults.values) {
      await shared.put(sharedHost('bad-${shared.vaultId}'));
    }
    await dana.sync();
    world.server.servesInstead = (record) =>
        '${record['id']}'.startsWith('bad') ? {...record, 'author': noamId} : record;
    Matcher asksAbout(String vaultId) =>
        throwsA(isA<EntriesWouldBeLeftOut>().having((e) => (e.vaultId, e.count), 'the question', (vaultId, 1)));
    await expectLater(dana.teams.removeMember(id, noamId), asksAbout(first));
    expect(dana.team.toRemove, {noamId});
    await expectLater(dana.teams.removeMember(id, noamId, losses: {first: 1}), asksAbout(second));
    await dana.teams.removeMember(id, noamId, losses: {first: 1, second: 1});
    expect(
      [dana.team.team.members.keys, dana.team.toRemove],
      [
        [danaId],
        <String>{},
      ],
    );
  });

  test('a removal that was interrupted is remembered until it is finished or taken back', () async {
    final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
    await dana.add(noam, TeamRole.editor);
    Future<void> interrupt() async {
      world.server.before = (call) {
        if (call == 'PUT vault key') throw ClientException('no answer');
      };
      await expectLater(dana.teams.removeMember(id, noamId), throwsA(isA<SyncFailure>()));
      world.server.before = null;
    }

    await interrupt();
    await dana.restart();
    expect(dana.team.toRemove, {noamId});
    await dana.sync();
    await dana.teams.takeBackEndOfAccess(id, vaultId, noamId);
    expect([dana.team.toRemove, dana.team.roleIn(vaultId, noamId)], [<String>{}, TeamRole.editor]);
    await interrupt();
    await dana.teams.removeMember(id, noamId);
    expect(
      [dana.team.toRemove, dana.team.team.members.keys],
      [
        <String>{},
        [danaId],
      ],
    );
  });

  test('a member without a chosen role leaves nothing to give, and a role given meanwhile stays', () async {
    final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
    Future<void> invite(Map<String, TeamRole> roles) async {
      await dana.teams.invite(id, noam.email);
      await noam.sync();
      await noam.teams.accept(noam.teams.received.single, compared: true);
      await dana.sync();
      await dana.teams.addMember(dana.teams.sent.single, roles: roles, compared: true);
    }

    world.server.before = (call) {
      if (call == 'POST events') throw ClientException('no answer');
    };
    await expectLater(invite({vaultId: TeamRole.manager}), throwsA(isA<SyncFailure>()));
    world.server.before = null;
    expect(dana.team.rolesToGive, hasLength(1));
    await dana.teams.addMember(dana.teams.sent.single, roles: const {}, compared: true);
    expect([dana.team.rolesToGive, dana.team.roleIn(vaultId, noamId)], [<String, Object>{}, null]);
    await dana.teams.setRole(id, vaultId, noamId, TeamRole.editor);
    dana.team.rolesToGive[noamId] = {vaultId: TeamRole.reader};
    await dana.teams.giveChosenRoles(id, noamId);
    expect((dana.team.rolesToGive.length, dana.team.roleIn(vaultId, noamId)), (0, TeamRole.editor));
  });

  test('a role that another owner gives at the same moment is not replaced by the chosen one', () async {
    final id = await dana.createTeam(), vaultId = dana.shared.vaultId;
    await dana.teams.invite(id, noam.email);
    await noam.sync();
    await noam.teams.accept(noam.teams.received.single, compared: true);
    await dana.sync();
    var events = 0;
    world.server.before = (call) {
      if (call != 'POST events' || ++events != 2) return;
      final team = world.server.teams[id]!, state = team.log.team.vaults[vaultId]!;
      team.vaults[vaultId]!.sealedKeys[noamId] = base64.encode(dana.shared.sealKeyTo(noam.vault.memberKeys.public));
      team.log = team.log.withChange(
        SetVault(
          vaultId,
          SharedVaultState(
            generation: state.generation,
            check: state.check,
            access: {...state.access, noamId: TeamRole.reader},
          ),
        ),
        account: danaId,
        keys: dana.vault.memberKeys,
      );
    };
    await dana.teams.addMember(dana.teams.sent.single, roles: {vaultId: TeamRole.manager}, compared: true);
    expect((dana.team.roleIn(vaultId, noamId), dana.team.rolesToGive.length), (TeamRole.reader, 0));
  });

  group('a comparison', () {
    test('counts for the address that was shown', () async {
      await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      expect(dana.teams.contact(noamId)!.compared, isTrue);
      world.server.accounts[noamId] = world.server.accounts[noamId]!.renamed('noam@other.test');
      await dana.sync();
      expect(dana.teams.contact(noamId)!.compared, isFalse);
      await dana.teams.noteCompared(noamId, 'noam@other.test', noam.vault.memberKeys.public);
      final contact = dana.teams.contact(noamId)!;
      expect(
        [contact.compared, contact.addresses],
        [
          true,
          {'noam@other.test'},
        ],
      );
    });

    test('of someone who took over an address says nothing about who had it before', () async {
      await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      final address = noam.email, ruth = await world.person(ruthId, 'ruth');
      world.server.accounts[noamId] = world.server.accounts[noamId]!.renamed('noam@other.test');
      await dana.sync();
      await dana.teams.noteCompared(ruthId, address, ruth.vault.memberKeys.public);
      expect((dana.teams.contact(ruthId)!.compared, dana.teams.contact(noamId)!.compared), (true, false));
    });

    test('does not count when that account accepts an invitation to another address', () async {
      final id = await dana.createTeam();
      await dana.add(noam, TeamRole.reader);
      await dana.teams.removeMember(id, noamId);
      await dana.teams.invite(id, 'someone@example.test');
      world.server.invitations.last['accepted_by'] = noamId;
      await dana.sync();
      expect(dana.teams.contact(noamId)!.compared, isFalse);
    });
  });

  test('the name of a vault that is gone is not written in the clear', () async {
    final id = await dana.createTeam();
    await dana.add(noam, TeamRole.reader);
    await dana.teams.deleteSharedVault(id, dana.shared.vaultId);
    await noam.sync();
    expect(noam.teams.ended.single.vault, 'Production');
    expect(File('${noam.teamsFolder.path}/teams.json').readAsStringSync(), isNot(contains('Production')));
    await noam.restart();
    expect((noam.teams.ended.single.why, noam.teams.ended.single.vault), (EndOfAccess.vaultDeleted, null));
  });

  test('a team that the server no longer has stays readable until the user removes it', () async {
    final id = await dana.createTeam();
    await dana.shared.put(sharedHost('web'));
    await dana.sync();
    world.server.teams.clear();
    await dana.sync();
    expect(dana.team.problem, TeamProblem.notOnServer);
    expect(dana.hosts, {'web': 'Web'});
    await dana.restart();
    expect(dana.hosts, {'web': 'Web'});
    await dana.sync();
    await dana.teams.removeFromDevice(id);
    expect((dana.teams.all.length, dana.vault.joinedTeams.length), (0, 0));
  });

  test('while teams are turned off, the copies stay and the own vault goes on', () async {
    await dana.createTeam();
    world.server.on = false;
    await dana.vault.put(sharedHost('own'));
    await dana.sync();
    expect((dana.teams.state, dana.engine.problem, dana.teams.vaults.length), (TeamsState.off, null, 1));
    expect(dana.vault.waitingChanges, 0);
  });

  test('erasing the vault, or another account, deletes the copies', () async {
    await dana.createTeam();
    expect(dana.teamsFolder.existsSync(), isTrue);
    await dana.vault.setAccount(null);
    await dana.vault.setAccount(
      const SyncAccount(
        server: 'https://other.example.test',
        email: 'dana@example.test',
        deviceId: 'device',
        deviceName: 'dana',
        token: 'none',
      ),
    );
    await dana.teams.idle;
    expect((dana.teams.all.length, dana.teamsFolder.existsSync()), (0, false));

    await noam.createTeam();
    await noam.vault.erase();
    await noam.teams.idle;
    expect((noam.teams.all.length, noam.teamsFolder.existsSync()), (0, false));
  });
}
