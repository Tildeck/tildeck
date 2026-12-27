import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/teams/shared_team.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/ui/account_page.dart';
import 'package:tildeck/ui/delete_account_page.dart';
import 'package:tildeck/ui/erase_vault_page.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/team_notices.dart';
import 'package:tildeck/vault/password_rules.dart';

import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'waits.dart';

final _shown = <TeamDevice>{};

extension on WidgetTester {
  Future<void> show(TeamDevice device) async {
    _shown.add(device);
    window(desktopWindow);
    await pumpWidget(
      localized(
        Scaffold(
          body: ListView(
            children: [
              EndedAccessNotice(teams: device.teams),
              for (final team in device.teams.teams) TeamNotices(teams: device.teams, team: team),
            ],
          ),
        ),
      ),
    );
    await pumpAndSettle();
  }

  Future<void> pushOn(String key) async {
    await ensureVisible(byKey(key));
    await tap(byKey(key));
    await pump();
  }

  Future<void> untilGone(String key) async {
    await until(() => byKey(key).evaluate().isEmpty, '$key to go');
    await pumpAndSettle();
  }

  Future<void> untilThere(String key) async {
    await until(() => byKey(key).evaluate().isNotEmpty, key);
    await pumpAndSettle();
  }

  Future<void> settled(TeamDevice device) => untilDone(device.sync, 'a sync');

  bool isOn(String key) => widget<ButtonStyleButton>(byKey(key)).enabled;

  Future<void> goOn(TeamDevice device) async {
    await runAsync(() async {
      final id = device.team.id;
      await device.teams.goOnAfterRestore(id, (await device.teams.readRestoredTeam(id))!);
    });
  }
}

Finder card(String name) => byKey('teamNotice-$name');

void testNotices(String description, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(description, (tester) async {
      _shown.clear();
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        for (final device in _shown) {
          await tester.settled(device);
        }
      }
    });

void main() {
  Future<(TeamDevice, TeamDevice)> daNoam(WidgetTester tester, {TeamRole role = TeamRole.editor}) async {
    final world = await tester.teamWorld();
    final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
    await tester.runAsync(() async {
      await dana.createTeam();
      await dana.shared.put(sharedHost('web'));
      await dana.add(noam, role);
    });
    return (dana, noam);
  }

  Future<TeamDevice> restoredAfterRemoval(WidgetTester tester) async {
    final (dana, _) = await daNoam(tester);
    await tester.runAsync(() async {
      final backup = dana.world.server.backup();
      await dana.teams.removeMember(dana.team.id, noamId);
      await dana.teams.renameTeam(dana.team.id, 'Renamed');
      dana.world.server.restore(backup);
      await dana.sync();
    });
    return dana;
  }

  testNotices('says nothing when there is nothing to say', (tester) async {
    final dana = await tester.withSharedVault([sharedHost('web')]);
    await tester.show(dana);
    expect(find.byType(Text), findsNothing);
    await tester.pumpWidget(localized(TeamAttentionLine(teams: dana.teams, onOpen: (_) {})));
    expect(find.byType(Text), findsNothing);
  });

  group('a restored server', () {
    testNotices('shows what was lost and who has access again, and goes on only after a confirmation', (tester) async {
      final dana = await restoredAfterRemoval(tester);
      await tester.show(dana);
      await tester.pushOn('reviewRestored');
      await tester.untilThere('sureRestored');
      expect(find.textContaining('noam@example.test\u2069 was removed from the team'), findsOneWidget);
      expect(find.textContaining('was taken off \u2068Production\u2069'), findsOneWidget);
      expect(find.textContaining('renamed to \u2068Renamed\u2069'), findsOneWidget);
      expect(find.textContaining('was added to the team'), findsNothing, reason: 'the server still has that');
      expect(find.text('\u2068noam@example.test\u2069'), findsOneWidget);
      expect(find.text('\u2068Production\u2069'), findsOneWidget);
      expect(tester.isOn('goOnAfterRestore'), isFalse);
      expect(dana.team.problem, TeamProblem.serverWentBack);

      await tester.pushOn('sureRestored');
      await tester.pushOn('goOnAfterRestore');
      await tester.untilGone('goOnAfterRestore');
      expect((dana.team.problem, dana.team.team.name), (null, 'Operations'));
      expect(card('serverWentBack'), findsNothing);
      expect(card('stillHasKey-${dana.shared.vaultId}'), findsOneWidget);
    });

    testNotices('that lost nothing still asks, and a server that does not answer can be asked again', (tester) async {
      final dana = await tester.withSharedVault([]);
      await tester.runAsync(() async {
        dana.world.server.restore(dana.world.server.backup());
        await dana.sync();
      });
      dana.own.offline = true;
      await tester.show(dana);
      await tester.pushOn('reviewRestored');
      await tester.until(() => find.textContaining('did not answer').evaluate().isNotEmpty, 'the error');
      dana.own.offline = false;
      await tester.pushOn('readRestoredAgain');
      await tester.untilThere('sureRestored');
      expect(find.textContaining('No change to members'), findsOneWidget);
      expect(find.textContaining('Nobody has more access'), findsOneWidget);
      expect(tester.isOn('goOnAfterRestore'), isFalse);
    });

    testNotices('names a role, a new owner, and a vault that were lost', (tester) async {
      final (dana, _) = await daNoam(tester, role: TeamRole.reader);
      await tester.runAsync(() async {
        final id = dana.team.id, backup = dana.world.server.backup();
        await dana.teams.setRole(id, dana.shared.vaultId, noamId, TeamRole.editor);
        await dana.teams.makeOwner(id, noamId);
        await dana.teams.createSharedVault(id, 'Staging');
        dana.world.server.restore(backup);
        await dana.sync();
      });
      await tester.show(dana);
      await tester.pushOn('reviewRestored');
      await tester.untilThere('sureRestored');
      expect(find.textContaining('became an editor in \u2068Production'), findsOneWidget);
      expect(find.textContaining('became an owner'), findsOneWidget);
      expect(find.textContaining('\u2068Staging\u2069 was created'), findsOneWidget);
      expect(find.textContaining('became a manager in \u2068Staging'), findsOneWidget);
    });

    testNotices('names someone who is an owner again', (tester) async {
      final (dana, _) = await daNoam(tester);
      await tester.runAsync(() async {
        await dana.teams.makeOwner(dana.team.id, noamId);
        final backup = dana.world.server.backup();
        await dana.teams.endOwnership(dana.team.id, noamId);
        dana.world.server.restore(backup);
        await dana.sync();
      });
      await tester.show(dana);
      await tester.pushOn('reviewRestored');
      await tester.untilThere('sureRestored');
      expect(find.textContaining('Owner'), findsWidgets);
      expect(find.text('\u2068noam@example.test\u2069'), findsOneWidget);
    });

    testNotices('someone who was removed is removed again, and then the changes are sent', (tester) async {
      final dana = await restoredAfterRemoval(tester);
      await tester.goOn(dana);
      final waiting = card('stillHasKey-${dana.shared.vaultId}');
      await tester.runAsync(() async {
        await dana.shared.put(sharedHost('later'));
        await dana.sync();
      });
      await tester.show(dana);
      expect(find.descendant(of: waiting, matching: find.textContaining('noam@example.test')), findsOneWidget);
      expect(dana.shared.waitingChanges, 1);
      await tester.pushOn('giveNewKey-${dana.shared.vaultId}');
      await tester.pumpAndSettle();
      expect(dana.team.team.members, contains(noamId));
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('teamNotice-stillHasKey-${dana.shared.vaultId}');
      await tester.settled(dana);
      expect(dana.team.team.members.keys, [danaId]);
      expect(dana.shared.waitingChanges, 0);
    });

    testNotices('an entry that cannot get the new key is left out only after a question', (tester) async {
      final dana = await restoredAfterRemoval(tester);
      await tester.goOn(dana);
      dana.world.server.servesInstead = (record) => record['id'] == 'web' ? {...record, 'author': noamId} : record;
      await tester.show(dana);
      final vaultId = dana.shared.vaultId;
      await tester.pushOn('giveNewKey-$vaultId');
      await tester.pumpAndSettle();
      await tester.pushOn('teamStepConfirm');
      await tester.until(() => find.text('Leave out 1 entry?').evaluate().isNotEmpty, 'the question');
      expect(dana.shared.generation, 1);
      await tester.pumpAndSettle();
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('teamNotice-stillHasKey-$vaultId');
      expect((dana.shared.generation, dana.shared.kept.single.id), (2, 'web'));
    });

    testNotices('someone who had lost one vault keeps the other, also when they were once out of the team', (
      tester,
    ) async {
      final (dana, _) = await daNoam(tester);
      final first = dana.shared.vaultId, id = dana.team.id;
      late String second;
      await tester.runAsync(() async {
        second = await dana.teams.createSharedVault(id, 'Staging', roles: {noamId: TeamRole.reader});
        final backup = dana.world.server.backup();
        await dana.teams.removeMember(id, noamId);
        dana.world.server.restore(backup);
        await dana.sync();
        await dana.teams.goOnAfterRestore(id, (await dana.teams.readRestoredTeam(id))!);
        for (final vault in [first, second]) {
          await dana.teams.letStay(id, vault, {noamId});
        }
        final later = dana.world.server.backup();
        await dana.teams.setRole(id, first, noamId, null);
        dana.world.server.restore(later);
        await dana.sync();
        await dana.teams.goOnAfterRestore(id, (await dana.teams.readRestoredTeam(id))!);
      });
      await tester.show(dana);
      await tester.pushOn('giveNewKey-$first');
      await tester.pumpAndSettle();
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('teamNotice-stillHasKey-$first');
      await tester.settled(dana);
      expect((dana.team.roleIn(first, noamId), dana.team.roleIn(second, noamId)), (null, TeamRole.reader));
    });

    testNotices('someone who was removed stays only after a warning', (tester) async {
      final dana = await restoredAfterRemoval(tester);
      await tester.goOn(dana);
      await tester.show(dana);
      await tester.pushOn('letStay-${dana.shared.vaultId}');
      await tester.pumpAndSettle();
      expect(find.textContaining('can read everything that you send'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(dana.team.removedPeopleWithKeyOf(dana.shared.vaultId), {noamId});
      await tester.pushOn('letStay-${dana.shared.vaultId}');
      await tester.pumpAndSettle();
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('teamNotice-stillHasKey-${dana.shared.vaultId}');
      expect(dana.team.removedPeopleWithKeyOf(dana.shared.vaultId), isEmpty);
    });

    testNotices('an editor cannot remove them again, but can let them stay', (tester) async {
      final (dana, noam) = await daNoam(tester);
      final ruth = await tester.personIn(dana.world, ruthId, 'ruth');
      await tester.runAsync(() async {
        await dana.add(ruth, TeamRole.editor);
        final backup = dana.world.server.backup();
        await dana.teams.removeMember(dana.team.id, ruthId);
        await noam.sync();
        dana.world.server.restore(backup);
        await noam.sync();
      });
      await tester.goOn(noam);
      await tester.show(noam);
      expect(byKey('letStay-${noam.shared.vaultId}'), findsOneWidget);
      expect(byKey('giveNewKey-${noam.shared.vaultId}'), findsNothing);
      expect(find.textContaining('Ask an owner of the team or a manager'), findsOneWidget);
    });

    testNotices('a vault that the server no longer has can be removed from the device', (tester) async {
      final dana = await tester.withSharedVault([]);
      await tester.runAsync(() async {
        final backup = dana.world.server.backup();
        await dana.teams.createSharedVault(dana.team.id, 'Staging');
        dana.world.server.restore(backup);
        await dana.sync();
      });
      final staging = dana.team.vaults.values.firstWhere((vault) => vault.name == 'Staging');
      await tester.goOn(dana);
      await tester.show(dana);
      expect(card('notOnServer-${staging.vaultId}'), findsOneWidget);
      await tester.pushOn('removeVault-${staging.vaultId}');
      await tester.pumpAndSettle();
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('teamNotice-notOnServer-${staging.vaultId}');
      expect((dana.team.vaults.length, staging.file.existsSync()), (1, false));
      await tester.settled(dana);
      expect(dana.team.vaultProblems, isEmpty);
    });
  });

  group('entries that differ from the server', () {
    Future<TeamDevice> withKept(WidgetTester tester) async {
      final dana = await tester.withSharedVault([sharedHost('web')]);
      await tester.runAsync(() async {
        final backup = dana.world.server.backup();
        await dana.shared.putAll([sharedHost('web', name: 'Newer'), sharedHost('since')]);
        await dana.sync();
        dana.world.server.restore(backup);
        await dana.sync();
      });
      await tester.goOn(dana);
      return dana;
    }

    testNotices('are shown side by side, and each is sent or dropped', (tester) async {
      final dana = await withKept(tester);
      await tester.show(dana);
      expect(find.textContaining('2 entries in \u2068Production\u2069 differ'), findsOneWidget);
      await tester.pushOn('openKept-${dana.shared.vaultId}');
      await tester.pumpAndSettle();
      Finder inEntry(String id, String text) =>
          find.descendant(of: byKey('kept-$id'), matching: find.textContaining(text));
      expect(inEntry('web', 'Newer'), findsWidgets);
      expect(inEntry('web', '\u2068Web\u2069 · \u2068deploy@web.example.com'), findsOneWidget);
      expect(inEntry('web', 'By \u2068${dana.vault.account!.email}'), findsOneWidget);
      expect(inEntry('since', 'Not there'), findsOneWidget);

      await tester.pushOn('sendKept-web');
      await tester.untilGone('kept-web');
      expect(dana.shared.waitingChanges, 1);
      await tester.pushOn('dropKept-since');
      await tester.pumpAndSettle();
      expect(dana.hosts, contains('since'));
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('kept-since');
      expect(card('kept-${dana.shared.vaultId}'), findsNothing);
      await tester.settled(dana);
      expect(dana.hosts, {'web': 'Newer'});
      expect(dana.shared.waitingChanges, 0);
    });

    testNotices('are sent all at once', (tester) async {
      final dana = await withKept(tester);
      await tester.show(dana);
      await tester.pushOn('openKept-${dana.shared.vaultId}');
      await tester.pumpAndSettle();
      await tester.pushOn('sendAllKept');
      await tester.untilGone('sendAllKept');
      await tester.settled(dana);
      expect((dana.shared.kept.length, dana.shared.waitingChanges), (0, 0));
      expect(dana.world.server.teams.values.single.vaults.values.single.records, hasLength(3));
    });

    testNotices('can only be dropped by a reader', (tester) async {
      final (dana, noam) = await daNoam(tester, role: TeamRole.reader);
      await tester.runAsync(() async {
        final backup = dana.world.server.backup();
        await dana.shared.put(sharedHost('since'));
        await dana.sync();
        await noam.sync();
        dana.world.server.restore(backup);
        await noam.sync();
      });
      await tester.goOn(noam);
      await tester.show(noam);
      await tester.pushOn('openKept-${noam.shared.vaultId}');
      await tester.pumpAndSettle();
      expect(byKey('sendKept-since'), findsNothing);
      expect(find.textContaining('Only someone who can edit the vault can send one'), findsOneWidget);
      await tester.pushOn('dropKept-since');
      await tester.pumpAndSettle();
      await tester.pushOn('teamStepConfirm');
      await tester.untilGone('kept-since');
      expect(noam.hosts.keys, ['web']);
    });
  });

  testNotices('an entry that was not accepted, and changes that were dropped, are counted', (tester) async {
    final (dana, noam) = await daNoam(tester);
    await tester.runAsync(() async {
      await noam.shared.put(sharedHost('not sent'));
      await dana.teams.setRole(dana.team.id, dana.shared.vaultId, noamId, TeamRole.reader);
      await noam.sync();
      dana.world.server.servesInstead = (record) => {...record, 'author': noamId};
      await dana.shared.put(sharedHost('forged'));
      await dana.sync();
      await noam.sync();
    });
    await tester.show(noam);
    expect(find.textContaining('1 entry of \u2068Production\u2069 was not accepted'), findsOneWidget);
    expect(find.textContaining('1 change in \u2068Production\u2069 was not sent'), findsOneWidget);
    await tester.pushOn('forgetDropped-${noam.shared.vaultId}');
    await tester.untilGone('teamNotice-dropped-${noam.shared.vaultId}');
    expect(noam.shared.droppedChanges, 0);
  });

  testNotices('access that ended is said once, with the changes that were not sent', (tester) async {
    final (dana, noam) = await daNoam(tester);
    await tester.runAsync(() async {
      await noam.shared.put(sharedHost('not sent'));
      await dana.teams.removeMember(dana.team.id, noamId);
      await noam.sync();
    });
    await tester.show(noam);
    expect(find.textContaining('You were removed from the team \u2068Operations\u2069. 1 change'), findsOneWidget);
    await tester.pushOn('forgetEnded');
    await tester.untilGone('teamNotice-ended');
    expect(noam.teams.ended, isEmpty);
  });

  testNotices('a team that the server no longer has is removed only after a confirmation', (tester) async {
    final dana = await tester.withSharedVault([sharedHost('web')]);
    await tester.runAsync(() async {
      dana.world.server.teams.clear();
      await dana.sync();
    });
    await tester.show(dana);
    expect(find.textContaining('copy them to your personal vault'), findsOneWidget);
    await tester.pushOn('removeTeam');
    await tester.pumpAndSettle();
    expect(dana.teams.teams, hasLength(1));
    await tester.pushOn('teamStepConfirm');
    await tester.until(() => dana.teams.teams.isEmpty, 'the team to go');
    await tester.settled(dana);
    expect(dana.vault.joinedTeams, isEmpty);
  });

  testNotices('a server without teams is named, and the copies stay', (tester) async {
    final dana = await tester.withSharedVault([sharedHost('web')]);
    dana.teams.state = TeamsState.off;
    await tester.show(dana);
    expect(card('off'), findsOneWidget);
    expect(dana.hosts, {'web': 'Web'});
  });

  testNotices('every other problem says what happened and that nothing is sent', (tester) async {
    final dana = await tester.withSharedVault([]);
    for (final problem in TeamProblem.values) {
      dana.team.problem = problem;
      await tester.show(dana);
      expect(card(problem.name), findsOneWidget);
      expect(find.textContaining('nothing is sent or received'), findsOneWidget);
    }
    dana.team.problem = null;
    for (final problem in SharedVaultProblem.values) {
      dana.team.vaultProblems[dana.shared.vaultId] = problem;
      await tester.show(dana);
      expect(card('${problem.name}-${dana.shared.vaultId}'), findsOneWidget);
      expect(byKey('removeVault-${dana.shared.vaultId}'), findsNothing, reason: 'the list still names the vault');
    }
  });

  testNotices('someone whose access is ending is told that their changes are not sent', (tester) async {
    final (dana, noam) = await daNoam(tester);
    await tester.runAsync(() async {
      dana.world.server.teams.values.single.notices.add({
        'vault_id': dana.shared.vaultId,
        'account_id': noamId,
        'given_by': danaId,
        'stays_as_reader': false,
      });
      await noam.sync();
    });
    await tester.show(noam);
    expect(card('ending-${noam.shared.vaultId}'), findsOneWidget);
    await tester.show(dana);
    expect(card('ending-${dana.shared.vaultId}'), findsNothing);
  });

  testNotices('the hosts page has a line that opens the team', (tester) async {
    final dana = await restoredAfterRemoval(tester);
    SharedTeam? opened;
    tester.window(desktopWindow);
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: HostsPage(
            vault: dana.vault,
            desktop: true,
            onConnect: (_) {},
            notice: TeamAttentionLine(teams: dana.teams, onOpen: (team) => opened = team),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pushOn('teamAttention');
    expect(opened, dana.team);
  });

  group('before the shared vaults leave this device', () {
    SyncServices servicesOf(TeamDevice device) => SyncServices(
      vault: device.vault,
      engine: device.engine,
      accounts: AccountService(vault: device.vault, engine: device.engine),
      checker: ServerChecker(client: device.own.client),
      commonPasswords: CommonPasswords({}),
      teams: device.teams,
    );

    testNotices('erasing says so, also while the vault is locked', (tester) async {
      final dana = await tester.withSharedVault([]);
      dana.vault.lock();
      tester.window(phoneScreen);
      await tester.pumpWidget(localized(EraseVaultPage(vault: dana.vault, sync: servicesOf(dana))));
      await tester.untilThere('eraseSharedVaults');

      final world = await tester.teamWorld();
      final noam = await tester.personIn(world, noamId, 'noam');
      expect(await tester.outside(() => noam.teams.hasCopies), isFalse);
    });

    testNotices('signing in after signing out says what another account does', (tester) async {
      final dana = await tester.withSharedVault([]);
      await tester.runAsync(() => dana.vault.setAccount(null));
      tester.window(phoneScreen);
      await tester.pumpWidget(localized(AccountPage(services: servicesOf(dana))));
      await tester.pumpAndSettle();
      expect(byKey('sharedVaultsLeave'), findsOneWidget);

      final world = await tester.teamWorld();
      final noam = await tester.personIn(world, noamId, 'noam');
      await tester.runAsync(() => noam.vault.setAccount(null));
      await tester.pumpWidget(localized(AccountPage(key: UniqueKey(), services: servicesOf(noam))));
      await tester.pumpAndSettle();
      expect(byKey('syncAddress'), findsOneWidget);
      expect(byKey('sharedVaultsLeave'), findsNothing);
    });

    testNotices('deleting the account warns the only owner', (tester) async {
      final (dana, noam) = await daNoam(tester);
      tester.window(phoneScreen);
      Future<void> open(TeamDevice device) async {
        await tester.pumpWidget(localized(DeleteAccountPage(key: UniqueKey(), services: servicesOf(device), days: 7)));
        await tester.pumpAndSettle();
      }

      await open(dana);
      expect(find.textContaining('You are the only owner of \u2068Operations\u2069'), findsOneWidget);
      await open(noam);
      expect(find.textContaining('Your teams stop syncing'), findsOneWidget);
      expect(byKey('onlyOwner'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => dana.teams.makeOwner(dana.team.id, noamId));
      await open(dana);
      expect(byKey('onlyOwner'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      dana.world.server.accounts[noamId]!.state = 'deleted';
      await tester.settled(dana);
      await open(dana);
      expect(byKey('onlyOwner'), findsOneWidget);
    });
  });
}
