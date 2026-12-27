import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/teams/shared_team.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/team_member.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/ui/account_page.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/ui/team_action.dart';
import 'package:tildeck/ui/teams_page.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck_api/api.dart' as api;

import 'fake_team_server.dart';
import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'waits.dart';

final t = lookupAppLocalizations(const Locale('en'));

SyncServices servicesOf(TeamDevice device, {bool withTeams = true}) => SyncServices(
  vault: device.vault,
  engine: device.engine,
  accounts: AccountService(vault: device.vault, engine: device.engine),
  checker: ServerChecker(client: device.own.client),
  commonPasswords: CommonPasswords({}),
  teams: withTeams ? device.teams : null,
);

String shownNumber(WidgetTester tester) =>
    tester.widget<Text>(byKey('securityNumber').last).data!.replaceAll('\n', ' ');

bool enabled(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(byKey(key).last).enabled;

extension on WidgetTester {
  Future<void> showTeams(TeamDevice device, {bool phone = false, String locale = 'en'}) async {
    window(phone ? const Size(400, 900) : desktopWindow);
    await pumpWidget(const SizedBox());
    await pumpWidget(
      localized(
        TeamsPage(teams: device.teams, onAccount: () {}),
        locale: locale,
      ),
    );
    if (device.teams.state != TeamsState.unknown || device.vault.account == null) await pumpAndSettle();
  }

  Future<void> showTeam(TeamDevice device, {bool phone = false}) async {
    await showTeams(device, phone: phone);
    await tapKey('team-${device.team.id}');
  }

  Future<void> activate(String key) async {
    await ensureVisible(byKey(key).last);
    await pumpAndSettle();
    await tapKey(key);
  }

  Future<void> pick(String field, String option) async {
    await activate(field);
    await tap(find.text(option).last);
    await saved();
  }

  Future<void> syncs(TeamDevice device) async {
    await untilDone(device.sync, 'the sync');
    await pumpAndSettle();
  }

  Future<void> close(TeamWorld world) async {
    await pumpWidget(const SizedBox());
    await untilDone(world.close, 'the devices to close');
  }
}

void main() {
  late TeamWorld world;
  late TeamDevice dana, noam;

  Future<void> meet(WidgetTester tester) async {
    world = await tester.teamWorld();
    dana = await tester.personIn(world, danaId, 'dana');
    noam = await tester.personIn(world, noamId, 'noam');
  }

  Future<void> share(WidgetTester tester, {TeamRole role = TeamRole.editor}) async {
    await meet(tester);
    await tester.outside(() async {
      await dana.createTeam();
      await dana.shared.putAll([sharedHost('web'), sharedHost('db', name: 'Database')]);
      await dana.sync();
      await dana.add(noam, role);
    });
  }

  group('the row in the settings', () {
    Future<void> showSettings(WidgetTester tester, TeamDevice device, {bool withTeams = true}) async {
      tester.window(desktopWindow);
      await tester.pumpWidget(
        localized(
          SettingsPage(
            vault: device.vault,
            settings: DeviceSettingsStore(initial: const DeviceSettings()),
            sync: servicesOf(device, withTeams: withTeams),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('is there without a team, and leads to the account when nobody is signed in', (tester) async {
      await meet(tester);
      await tester.outside(() => dana.vault.setAccount(null));
      await showSettings(tester, dana);
      await tester.tapKey('settings-team');
      expect(find.text(t.teamNeedsAccount), findsOneWidget);
      expect(byKey('newTeam'), findsNothing);
      await tester.tapKey('teamOpenAccount');
      expect(byKey('syncAddress'), findsOneWidget);
      await tester.close(world);
    });

    testWidgets('is left out when the app has no teams', (tester) async {
      await meet(tester);
      await showSettings(tester, dana, withTeams: false);
      expect(byKey('settings-account'), findsOneWidget);
      expect(byKey('settings-team'), findsNothing);
      await tester.close(world);
    });
  });

  testWidgets('each state of the server is explained, and a team is created only while teams are on', (tester) async {
    await meet(tester);
    for (final (state, text) in [
      (TeamsState.off, t.teamOff),
      (TeamsState.unavailable, t.teamUnavailable),
      (TeamsState.unreadable, t.teamUnreadable),
      (TeamsState.otherKeysOnServer, t.teamOtherKeysOnServer),
      (TeamsState.otherAccountOnServer, t.teamOtherAccount),
    ]) {
      dana.teams.state = state;
      await tester.showTeams(dana);
      expect(find.text(text), findsOneWidget);
      expect(byKey('newTeam'), findsNothing);
    }
    dana.teams.state = TeamsState.unknown;
    await tester.showTeams(dana);
    expect(byKey('teamsLoading'), findsOneWidget);
    await tester.syncs(dana);
    expect(byKey('teamsLoading'), findsNothing);
    expect(byKey('newTeam'), findsOneWidget);
    await tester.close(world);
  });

  testWidgets('the copies of an earlier account are removed only after a question', (tester) async {
    await share(tester);
    final account = world.server.accounts[danaId]!;
    world.server.accounts[danaId] = FakeAccount(ruthId, account.email)..keys = account.keys;
    await tester.outside(dana.restart);
    await tester.syncs(dana);
    await tester.showTeams(dana);
    await tester.tapKey('removeOtherAccount');
    expect(find.text(t.teamOtherAccountRemoveBody), findsOneWidget);
    await tester.tap(find.text(t.cancel));
    await tester.pumpAndSettle();
    expect(dana.teams.all, hasLength(1));
    await tester.tapKey('removeOtherAccount');
    await tester.tapKey('teamStepConfirm');
    await tester.until(() => dana.teams.state == TeamsState.on, 'the teams of the account');
    await tester.pumpAndSettle();
    expect((dana.teams.all.length, byKey('newTeam').evaluate().length), (0, 1));
    await tester.close(world);
  });

  testWidgets('two people: a team, a vault, an invitation, both comparisons, and a role', (tester) async {
    await meet(tester);
    await tester.syncs(dana);
    await tester.showTeams(dana);
    expect(find.text(t.teamNumberLater), findsOneWidget);
    await tester.tapKey('newTeam');
    expect(enabled(tester, 'teamConfirm'), isFalse);
    await tester.type('teamField', 'x' * 201);
    expect(find.text(t.teamNameTooLong), findsOneWidget);
    expect(enabled(tester, 'teamConfirm'), isFalse);
    await tester.type('teamField', 'Operations');
    await tester.tapKey('teamConfirm');
    expect(dana.team.team.name, 'Operations');
    expect(shownNumber(tester), dana.teams.ownSecurityNumber);
    expect(tester.widget<Text>(byKey('securityNumber')).textDirection, TextDirection.ltr);

    await tester.tapKey('team-${dana.team.id}');
    expect(find.text(t.teamOnlyOwner), findsOneWidget);
    await tester.activate('newVault');
    await tester.type('teamField', 'Production');
    await tester.tapKey('teamConfirm');
    expect(dana.shared.name, 'Production');
    expect(byKey('teamVault-${dana.shared.vaultId}'), findsOneWidget);
    await tester.activate('invite');
    expect(find.text(t.teamInviteHelp), findsOneWidget);
    await tester.type('teamField', noam.email);
    await tester.tapKey('teamConfirm');
    final sent = dana.teams.sent.single;
    expect(byKey('sent-${sent.id}'), findsOneWidget);
    expect(byKey('add-${sent.id}'), findsNothing);

    await tester.showTeams(noam);
    await tester.syncs(noam);
    final received = noam.teams.received.single;
    await tester.tapKey('accept-${received.id}');
    expect(shownNumber(tester), dana.teams.ownSecurityNumber);
    await tester.tapKey('compareCancel');
    expect(noam.vault.joinedTeams, isEmpty);
    await tester.tapKey('accept-${received.id}');
    await tester.tapKey('compareMatches');
    expect(byKey('acceptedNowWait'), findsOneWidget);
    expect(find.text(t.teamAcceptedBody(dana.email)), findsOneWidget);
    expect(shownNumber(tester), noam.teams.ownSecurityNumber);
    await tester.tapKey('teamClose');
    expect(find.text(t.teamAcceptedWaits(dana.email)), findsOneWidget);
    expect(byKey('accept-${received.id}'), findsNothing);
    expect(noam.teams.contact(danaId)?.compared, isTrue);

    await tester.showTeam(dana);
    await tester.syncs(dana);
    await tester.activate('add-${sent.id}');
    expect(shownNumber(tester), noam.teams.ownSecurityNumber);
    await tester.tapKey('compareWithout');
    expect(find.textContaining(t.teamReaderHelp, findRichText: true), findsOneWidget);
    await tester.pick('role-${dana.shared.vaultId}', t.teamRoleReader);
    await tester.tapKey('teamConfirm');
    expect(dana.team.roleIn(dana.shared.vaultId, noamId), TeamRole.reader);
    expect(byKey('notCompared-$noamId'), findsOneWidget);
    expect(byKey('sent-${sent.id}'), findsNothing);

    await tester.showTeams(noam);
    await tester.syncs(noam);
    expect(byKey('team-${noam.team.id}'), findsOneWidget);
    expect(noam.shared.role, TeamRole.reader);
    await tester.close(world);
  });

  testWidgets('a member who was not compared can be compared later', (tester) async {
    await share(tester);
    await tester.showTeam(noam);
    expect(byKey('notCompared-$danaId'), findsNothing);
    await tester.untilDone(() => noam.vault.delete(noam.vault.teamContacts.single.id), 'the contact to go');
    await tester.syncs(noam);
    expect(byKey('notCompared-$danaId'), findsOneWidget);
    await tester.activate('person-$danaId');
    expect(shownNumber(tester), dana.teams.ownSecurityNumber);
    await tester.activate('noteCompared');
    expect(noam.teams.contact(danaId)?.compared, isTrue);
    expect(byKey('noteCompared'), findsNothing);
    expect(byKey('numberCompared'), findsOneWidget);
    await tester.close(world);
  });

  testWidgets('a known account with another address is shown with both and counts as not compared', (tester) async {
    await share(tester);
    world.server.accounts[danaId] = world.server.accounts[danaId]!.renamed('dana@other.test');
    await tester.syncs(noam);
    await tester.showTeam(noam);
    expect(byKey('notCompared-$danaId'), findsOneWidget);
    await tester.activate('person-$danaId');
    expect(find.text(t.teamOtherAddresses(dana.email)), findsOneWidget);
    await tester.activate('noteCompared');
    expect(find.text(t.teamOtherAddresses(dana.email)), findsNothing);
    expect(byKey('numberCompared'), findsOneWidget);
    await tester.close(world);
  });

  testWidgets('a higher role is given at once, a lower one names the vault and the hosts to change', (tester) async {
    await share(tester, role: TeamRole.reader);
    final id = dana.shared.vaultId;
    await tester.showTeam(dana);
    await tester.activate('person-$noamId');
    await tester.activate('roleIn-$id');
    expect(find.textContaining(t.teamReaderHelp, findRichText: true), findsOneWidget);
    expect(enabled(tester, 'teamConfirm'), isFalse);
    await tester.pick('role', t.teamRoleManager);
    expect(byKey('lostAccess'), findsNothing);
    await tester.tapKey('teamConfirm');
    expect((dana.team.roleIn(id, noamId), dana.shared.generation), (TeamRole.manager, 1));

    await tester.activate('roleIn-$id');
    await tester.pick('role', t.teamRoleReader);
    expect(byKey('lostAccess'), findsOneWidget);
    expect(find.descendant(of: byKey('lostAccess'), matching: find.text('Production')), findsOneWidget);
    expect(find.textContaining(t.teamCouldCopy(noam.email)), findsOneWidget);
    expect(find.textContaining(t.teamCouldEdit(noam.email)), findsOneWidget);
    await tester.openPart('hostsToChange');
    expect(find.text('db.example.com'), findsOneWidget);
    await tester.activate('teamConfirm');
    expect((dana.team.roleIn(id, noamId), dana.shared.generation), (TeamRole.reader, 2));
    expect(byKey('accessEnded'), findsOneWidget);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await tester.tapKey('copyHostsToChange');
    expect(copied!.split('\n'), unorderedEquals(['Web\tweb.example.com', 'Database\tdb.example.com']));
    await tester.tapKey('teamClose');
    expect(byKey('accessEnded'), findsNothing);
    await tester.close(world);
  });

  testWidgets('removing someone gives the vault a new key, and their open page says so', (tester) async {
    await share(tester);
    await tester.showTeam(dana);
    await tester.activate('person-$noamId');
    await tester.activate('removePerson');
    expect(byKey('lostAccess'), findsOneWidget);
    await tester.tapKey('teamConfirm');
    await tester.tapKey('teamClose');
    expect((dana.team.team.members.keys.single, dana.shared.generation), (danaId, 2));
    expect(byKey('person-$noamId'), findsNothing);
    expect(byKey('removePerson'), findsNothing);

    await tester.showTeam(noam);
    await tester.syncs(noam);
    expect(find.text(t.teamErrorGone), findsOneWidget);
    await tester.close(world);
  });

  testWidgets('entries that do not open are left out only after the user agrees', (tester) async {
    await share(tester);
    world.server.servesInstead = (record) => record['id'] == 'web' ? {...record, 'author': noamId} : record;
    await tester.showTeam(dana);
    await tester.activate('teamVault-${dana.shared.vaultId}');
    await tester.activate('access-$noamId');
    await tester.pick('role', t.teamRoleNone);
    await tester.activate('teamConfirm');
    expect(byKey('teamLeftOut'), findsOneWidget);
    expect(dana.shared.generation, 1);
    await tester.tapKey('teamConfirm');
    expect(dana.shared.generation, 2);
    expect(dana.team.roleIn(dana.shared.vaultId, noamId), isNull);
    await tester.close(world);
  });

  testWidgets('an interrupted addition offers to give the roles that remain', (tester) async {
    await meet(tester);
    await tester.outside(() async {
      await dana.createTeam();
      await dana.teams.invite(dana.team.id, noam.email);
      await noam.sync();
      await noam.teams.accept(noam.teams.received.single, compared: true);
      await dana.sync();
    });
    await tester.showTeam(dana);
    var events = 0;
    world.server.before = (call) {
      if (call == 'POST events' && ++events == 2) world.server.losesAnswersOf.add(call);
    };
    await tester.activate('add-${dana.teams.sent.single.id}');
    await tester.tapKey('compareMatches');
    await tester.pick('role-${dana.shared.vaultId}', t.teamRoleEditor);
    await tester.tapKey('teamConfirm');
    expect(find.text(t.teamErrorUnanswered), findsOneWidget);
    await tester.tapKey('teamCancel');
    await tester.syncs(dana);
    await tester.activate('giveRoles-$noamId');
    expect(dana.team.rolesToGive, isEmpty);
    expect(byKey('giveRoles-$noamId'), findsNothing);
    expect(dana.team.roleIn(dana.shared.vaultId, noamId), TeamRole.editor);
    await tester.close(world);
  });

  testWidgets('the only owner cannot leave, a second one makes it possible', (tester) async {
    await share(tester);
    await tester.showTeam(dana);
    expect(byKey('onlyOwnerStays'), findsOneWidget);
    expect(enabled(tester, 'leaveTeam'), isFalse);
    await tester.activate('person-$danaId');
    expect(byKey('endOwnership'), findsNothing);
    await tester.tap(find.byTooltip(t.close));
    await tester.pumpAndSettle();
    await tester.activate('person-$noamId');
    await tester.activate('makeOwner');
    await tester.tapKey('teamConfirm');
    expect(dana.team.team.owners, {danaId, noamId});
    expect(byKey('endOwnership'), findsOneWidget);
    await tester.tap(find.byTooltip(t.close));
    await tester.pumpAndSettle();
    expect(byKey('onlyOwnerStays'), findsNothing);
    expect(find.text(t.teamOnlyOwner), findsNothing);
    await tester.activate('leaveTeam');
    await tester.tapKey('teamConfirm');
    expect(dana.teams.teams, isEmpty);
    expect(byKey('newTeam'), findsOneWidget);

    await tester.syncs(noam);
    await tester.showTeam(noam);
    expect(find.text(t.teamLeftMark), findsOneWidget);
    await tester.activate('person-$danaId');
    expect(find.text(t.teamStillHasKey), findsOneWidget);
    expect(byKey('makeOwner'), findsNothing);
    await tester.close(world);
  });

  testWidgets('an owner renames and deletes, other members get no such action', (tester) async {
    await share(tester);
    await tester.showTeam(noam);
    for (final key in ['renameTeam', 'deleteTeam', 'newVault', 'invite']) {
      expect(byKey(key), findsNothing, reason: key);
    }
    await tester.activate('person-$danaId');
    expect(byKey('removePerson'), findsNothing);
    await tester.tap(find.byTooltip(t.close));
    await tester.pumpAndSettle();
    await tester.activate('teamVault-${noam.shared.vaultId}');
    expect(byKey('renameVault'), findsNothing);
    expect(byKey('deleteVault'), findsNothing);

    await tester.showTeam(dana);
    await tester.activate('renameTeam');
    await tester.type('teamField', 'Servers');
    await tester.tapKey('teamConfirm');
    expect(find.widgetWithText(AppBar, 'Servers'), findsOneWidget);
    await tester.activate('teamVault-${dana.shared.vaultId}');
    await tester.activate('renameVault');
    await tester.type('teamField', 'Live');
    await tester.tapKey('teamConfirm');
    expect(find.widgetWithText(AppBar, 'Live'), findsOneWidget);
    await tester.syncs(noam);
    expect((noam.team.team.name, noam.shared.name), ('Servers', 'Live'));
    await tester.activate('deleteVault');
    await tester.tapKey('teamConfirm');
    expect(dana.team.vaults, isEmpty);
    await tester.activate('deleteTeam');
    await tester.tapKey('teamConfirm');
    expect(dana.teams.teams, isEmpty);
    expect(byKey('newTeam'), findsOneWidget);
    await tester.close(world);
  });

  group('access that is about to end', () {
    void announce(String givenBy, String account, {bool staysAsReader = false}) =>
        world.server.teams.values.single.notices.add({
          'vault_id': dana.shared.vaultId,
          'account_id': account,
          'given_by': givenBy,
          'stays_as_reader': staysAsReader,
        });

    testWidgets('is finished with a new key, or taken back', (tester) async {
      await share(tester);
      announce(danaId, noamId);
      await tester.syncs(dana);
      await tester.showTeam(dana);
      expect(find.text(t.teamVaultNeedsKey), findsOneWidget);
      await tester.activate('teamVault-${dana.shared.vaultId}');
      expect(find.text(t.teamEnding(dana.email, noam.email)), findsOneWidget);
      await tester.activate('takeBack-$noamId');
      expect(byKey('ending-$noamId'), findsNothing);
      expect(byKey('replaceKey'), findsNothing);

      announce(danaId, noamId, staysAsReader: true);
      await tester.syncs(dana);
      expect(find.text(t.teamEndingToReader(dana.email, noam.email)), findsOneWidget);
      await tester.activate('replaceKey');
      expect(byKey('lostAccess'), findsOneWidget);
      await tester.tapKey('teamConfirm');
      await tester.tapKey('teamClose');
      expect((dana.shared.generation, dana.team.roleIn(dana.shared.vaultId, noamId)), (2, TeamRole.reader));
      expect(byKey('ending-$noamId'), findsNothing);
      await tester.close(world);
    });

    testWidgets('and was interrupted is finished from the page of the team', (tester) async {
      await share(tester);
      world.server.before = (call) {
        if (call == 'PUT vault key') throw ClientException('no answer');
      };
      await tester.showTeam(dana);
      await tester.activate('person-$noamId');
      await tester.activate('removePerson');
      await tester.tapKey('teamConfirm');
      world.server.before = null;
      await tester.syncs(dana);
      await tester.showTeam(dana);
      expect(find.text(t.teamRemovalRemains(noam.email)), findsOneWidget);
      await tester.activate('finishRemoval-$noamId');
      expect((dana.team.team.members.keys.single, dana.shared.generation), (danaId, 2));
      expect(byKey('finishRemoval-$noamId'), findsNothing);
      await tester.close(world);
    });

    testWidgets('is taken back by a manager only when they announced it, and never by the one who loses it', (
      tester,
    ) async {
      await share(tester, role: TeamRole.manager);
      final ruth = await tester.personIn(world, ruthId, 'ruth');
      await tester.outside(() => dana.add(ruth, TeamRole.editor));
      announce(danaId, ruthId);
      await tester.syncs(noam);
      await tester.showTeam(noam);
      await tester.activate('teamVault-${noam.shared.vaultId}');
      expect(byKey('takeBack-$ruthId'), findsNothing);
      expect(byKey('replaceKey'), findsOneWidget);

      announce(danaId, noamId);
      await tester.syncs(noam);
      expect(find.text(t.teamEndingYours(dana.email)), findsOneWidget);
      expect(byKey('replaceKey'), findsNothing);
      await tester.close(world);
    });
  });

  testWidgets('an owner replaces a key that does not open', (tester) async {
    await share(tester, role: TeamRole.manager);
    final id = dana.team.id, vaultId = dana.shared.vaultId;
    final onServer = world.server.teams[id]!.vaults[vaultId]!, earlierKey = onServer.sealedKeys[danaId]!;
    await tester.outside(() => noam.teams.replaceKey(id, vaultId));
    onServer.sealedKeys[danaId] = earlierKey;
    await tester.syncs(dana);
    await tester.showTeam(dana);
    await tester.activate('teamVault-$vaultId');
    expect(find.text(t.teamVaultOtherKey), findsOneWidget);
    await tester.activate('replaceKey');
    await tester.tapKey('teamConfirm');
    expect(byKey('teamLeftOut'), findsOneWidget);
    await tester.tapKey('teamConfirm');
    expect((dana.shared.generation, dana.team.vaultProblems.length), (3, 0));
    await tester.close(world);
  });

  testWidgets('a long action shows its progress and is not started twice', (tester) async {
    await meet(tester);
    await tester.syncs(dana);
    await tester.showTeams(dana);
    await tester.tapKey('newTeam');
    await tester.type('teamField', 'Operations');
    final answer = Completer<void>();
    dana.own.duringAnswer = () => answer.future;
    await tester.tap(byKey('teamConfirm'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(byKey('teamWorking'), findsOneWidget);
    expect((enabled(tester, 'teamConfirm'), enabled(tester, 'teamCancel')), (false, false));
    await tester.tap(byKey('teamConfirm'));
    await tester.tapAt(Offset.zero);
    await tester.pump(const Duration(milliseconds: 50));
    expect(byKey('teamWorking'), findsOneWidget);
    dana.own.duringAnswer = null;
    answer.complete();
    await tester.saved();
    expect(byKey('teamWorking'), findsNothing);
    expect(world.server.calls.where((call) => call == 'POST teams'), hasLength(1));
    expect(dana.teams.teams, hasLength(1));
    await tester.close(world);
  });

  testWidgets('a team that stopped can be read but not changed', (tester) async {
    await share(tester);
    dana.team.problem = TeamProblem.serverWentBack;
    await tester.showTeams(dana);
    expect(find.text(t.teamStoppedMark), findsOneWidget);
    await tester.tapKey('team-${dana.team.id}');
    expect(byKey('person-$noamId'), findsOneWidget);
    for (final key in ['renameTeam', 'deleteTeam', 'leaveTeam', 'newVault', 'invite']) {
      expect(byKey(key), findsNothing, reason: key);
    }
    dana.team.problem = null;
    await tester.close(world);
  });

  testWidgets('the pages fit a phone in both languages', (tester) async {
    await share(tester);
    for (final locale in ['en', 'he']) {
      await tester.showTeams(dana, phone: true, locale: locale);
      await tester.activate('team-${dana.team.id}');
      await tester.activate('person-$noamId');
      await tester.activate('removePerson');
      expect(tester.takeException(), isNull, reason: locale);
    }
    await tester.close(world);
  });

  test('every way in which an action fails has a text of its own', () {
    final codes = [
      for (final code in api.ErrorCode.values)
        if ('$code'.startsWith(RegExp('team|shared_vault|member_keys'))) '$code',
    ];
    expect(codes, hasLength(greaterThan(12)));
    for (final failure in [
      for (final code in codes) SyncFailure(409, code),
      for (final why in TeamStop.values) TeamActionStopped(why),
      const SyncFailure(0, null),
      const OtherMemberKeysOnServer(),
      const BrokenTeamList('rule'),
      const TeamNeedsNewerApp(),
      StateError('locked'),
    ]) {
      expect(teamErrorText(t, failure), isNot(t.errorSyncFailed), reason: '$failure');
    }
  });
}
