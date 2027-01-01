import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../teams/shared_team.dart';
import '../teams/teams.dart';
import '../theme.dart';
import '../vault/models.dart';
import 'asks_before_closing.dart' show closeRouteOf;
import 'form_section.dart';
import 'team_action.dart';
import 'team_people.dart';
import 'vault_screen.dart' show NoticeBox;

String vaultProblemText(AppLocalizations t, SharedVaultProblem problem) => switch (problem) {
  SharedVaultProblem.otherKey => t.teamVaultOtherKey,
  SharedVaultProblem.notOnServer => t.teamVaultNotOnServer,
  SharedVaultProblem.full => t.teamVaultFull,
};

class TeamVaultPage extends StatelessWidget {
  const TeamVaultPage({super.key, required this.teams, required this.teamId, required this.vaultId});

  final Teams teams;
  final String teamId;
  final String vaultId;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([teams, teams.vault]),
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final team = teams.team(teamId);
      if (team == null || !team.vaultIds.contains(vaultId)) {
        return TeamFrame(title: '', children: [Text(t.teamErrorVaultGone)]);
      }
      return TeamFrame(title: nameOfVault(t, team, vaultId), children: _content(context, team));
    },
  );

  List<Widget> _content(BuildContext context, SharedTeam team) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final manages = mayManage(teams, team, vaultId), leads = mayChange(teams, team) && team.isOwner;
    final notices = team.noticesIn(vaultId);
    final shown = [
      for (final account in membersInOrder(t, teams, team))
        if (manages || team.roleIn(vaultId, account) != null) account,
    ];
    return [
      Text(t.teamYourRole(roleName(t, team.roleIn(vaultId))), style: TextStyle(color: c.muted)),
      if (team.vaultProblems[vaultId] case final problem?) ...[
        const SizedBox(height: 14),
        NoticeBox(icon: Icons.warning_amber_rounded, color: c.danger, text: vaultProblemText(t, problem)),
      ],
      for (final notice in notices) ...[
        const SizedBox(height: 14),
        _EndingAccess(teams: teams, team: team, notice: notice, manages: manages),
      ],
      if (mayGiveNewKey(teams, team, vaultId) && (notices.isNotEmpty || !manages))
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const ValueKey('replaceKey'),
              icon: const Icon(Icons.key_rounded, size: 18),
              label: Text(t.teamNewKey),
              onPressed: () => _replaceKey(context, team, notices),
            ),
          ),
        ),
      FormSectionTitle(t.teamAccess),
      for (final account in shown)
        VaultRoleRow(
          name: 'access-$account',
          title: personName(t, teams, team, account),
          isAddress: true,
          marks: personMarks(context, teams, team, account),
          role: team.roleIn(vaultId, account),
          onTap: !manages || account == team.account || team.team.owners.contains(account)
              ? null
              : () => changeRole(context, teams, team, vaultId, account),
        ),
      if (leads) ...[
        const SizedBox(height: 22),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            if (manages)
              OutlinedButton(
                key: const ValueKey('renameVault'),
                onPressed: () => _rename(context, team),
                child: Text(t.teamRenameVault),
              ),
            OutlinedButton(
              key: const ValueKey('deleteVault'),
              style: OutlinedButton.styleFrom(foregroundColor: c.danger),
              onPressed: () => _delete(context, team),
              child: Text(t.teamDeleteVault),
            ),
          ],
        ),
      ],
    ];
  }

  Future<void> _replaceKey(BuildContext context, SharedTeam team, List<api.AccessNotice> notices) {
    final t = AppLocalizations.of(context);
    final accounts = {for (final notice in notices) notice.accountId};
    final people = [for (final account in accounts) personName(t, teams, team, account)].join(', ');
    final lost = accessOf(
      team,
      accounts,
      inVault: vaultId,
      stayingAsReaders: {
        for (final notice in notices)
          if (notice.staysAsReader) notice.accountId,
      },
    );
    return showTeamAction(
      context,
      title: t.teamNewKeyTitle(nameOfVault(t, team, vaultId)),
      confirm: t.teamNewKey,
      body: (_) => accounts.isEmpty
          ? Text(t.teamNewKeyBody, style: const TextStyle(height: 1.45))
          : LostAccessWarning(person: people, lost: lost),
      run: ({required losses}) => teams.replaceKey(teamId, vaultId, losses: losses),
      after: () => afterLostAccess(t, lost),
    );
  }

  Future<void> _rename(BuildContext context, SharedTeam team) {
    final t = AppLocalizations.of(context);
    final shared = team.vaults[vaultId]!;
    return showTeamField(
      context,
      title: t.teamRenameVault,
      label: t.teamVaultNameLabel,
      initial: shared.name,
      confirm: t.save,
      run: (name) async {
        await shared.put(SharedVaultNameEntry(name));
        await teams.engine.sync();
      },
    );
  }

  Future<void> _delete(BuildContext context, SharedTeam team) async {
    final t = AppLocalizations.of(context);
    final deleted = await showTeamAction(
      context,
      title: t.teamDeleteTitle(nameOfVault(t, team, vaultId)),
      confirm: t.teamDeleteVault,
      danger: true,
      body: (_) => Text(t.teamDeleteVaultBody, style: const TextStyle(height: 1.45)),
      run: ({required losses}) => teams.deleteSharedVault(teamId, vaultId),
    );
    if (deleted && context.mounted) closeRouteOf<void>(context);
  }
}

class _EndingAccess extends StatelessWidget {
  const _EndingAccess({required this.teams, required this.team, required this.notice, required this.manages});

  final Teams teams;
  final SharedTeam team;
  final api.AccessNotice notice;
  final bool manages;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final by = personName(t, teams, team, notice.givenBy), person = personName(t, teams, team, notice.accountId);
    return Column(
      key: ValueKey('ending-${notice.accountId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NoticeBox(
          icon: Icons.warning_amber_rounded,
          color: context.colors.danger,
          text: notice.accountId == team.account
              ? t.teamEndingYours(by)
              : notice.staysAsReader
              ? t.teamEndingToReader(by, person)
              : t.teamEnding(by, person),
        ),
        if (manages && (team.isOwner || notice.givenBy == team.account))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: ValueKey('takeBack-${notice.accountId}'),
              onPressed: () => showTeamAction(
                context,
                title: t.teamTakeBack,
                run: ({required losses}) => teams.takeBackEndOfAccess(team.id, notice.vaultId, notice.accountId),
              ),
              child: Text(t.teamTakeBack),
            ),
          ),
      ],
    );
  }
}
