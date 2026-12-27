import 'dart:convert';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../teams/shared_team.dart';
import '../teams/teams.dart';
import '../theme.dart';
import 'asks_before_closing.dart' show closeRouteOf;
import 'form_section.dart';
import 'item_card.dart';
import 'team_action.dart';
import 'team_invitations.dart';
import 'team_notices.dart';
import 'team_people.dart';
import 'team_vault_page.dart';
import 'vault_screen.dart' show NoticeBox;

const _longestNameInBytes = 200;

String? teamNameProblem(AppLocalizations t, String name) =>
    utf8.encode(name).length > _longestNameInBytes ? t.teamNameTooLong : null;

class TeamPage extends StatelessWidget {
  const TeamPage({super.key, required this.teams, required this.teamId});

  final Teams teams;
  final String teamId;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([teams, teams.vault]),
    builder: (context, _) {
      final team = teams.team(teamId);
      return team == null || team.isGone
          ? TeamFrame(title: '', children: [Text(AppLocalizations.of(context).teamErrorGone)])
          : TeamFrame(title: team.team.name, children: _content(context, team));
    },
  );

  List<Widget> _content(BuildContext context, SharedTeam team) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final changes = mayChange(teams, team), leads = changes && team.isOwner;
    final isOnlyOwner = team.isOwner && team.team.owners.length == 1;
    final sent = [
      for (final invitation in teams.sent)
        if (invitation.teamId == teamId) invitation,
    ];
    return [
      TeamNotices(teams: teams, team: team),
      if (isOnlyOwner) NoticeBox(icon: Icons.group_add_outlined, color: c.brand, text: t.teamOnlyOwner),
      if (changes)
        for (final account in team.rolesToGive.keys)
          if (team.team.members.containsKey(account)) _RolesToGive(teams: teams, team: team, account: account),
      if (leads)
        for (final account in team.toRemove)
          _Unfinished(
            text: t.teamRemovalRemains(personName(t, teams, team, account)),
            name: 'finishRemoval-$account',
            action: t.teamFinishRemoval,
            run: ({required losses}) => teams.removeMember(team.id, account, losses: losses),
          ),
      FormSectionTitle(t.teamVaults, first: !isOnlyOwner),
      for (final id in team.vaultIds) _VaultCard(teams: teams, team: team, vaultId: id),
      if (team.vaultIds.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(t.teamNoVaults, style: TextStyle(color: c.muted)),
        ),
      if (leads)
        _AddButton(
          name: 'newVault',
          label: t.teamNewVault,
          onPressed: () => showTeamField(
            context,
            title: t.teamNewVault,
            label: t.teamVaultNameLabel,
            help: t.teamNewVaultHelp,
            confirm: t.create,
            run: (name) => teams.createSharedVault(teamId, name),
          ),
        ),
      FormSectionTitle(t.teamPeople),
      for (final account in membersInOrder(t, teams, team)) PersonCard(teams: teams, team: team, account: account),
      if (sent.isNotEmpty) FormSectionTitle(t.teamSent),
      for (final invitation in sent) SentInvitationCard(teams: teams, team: team, invitation: invitation),
      if (changes && team.mayInvite)
        _AddButton(name: 'invite', label: t.teamInvite, onPressed: () => inviteToTeam(context, teams, team)),
      if (changes) ...[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 22),
          child: Divider(height: 1, color: c.line),
        ),
        if (isOnlyOwner)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              t.teamOnlyOwnerStays,
              key: const ValueKey('onlyOwnerStays'),
              style: TextStyle(color: c.muted, height: 1.45),
            ),
          ),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            if (leads)
              OutlinedButton(
                key: const ValueKey('renameTeam'),
                onPressed: () => showTeamField(
                  context,
                  title: t.teamRename,
                  label: t.teamNameLabel,
                  help: t.teamNameHelp,
                  initial: team.team.name,
                  confirm: t.save,
                  problemWith: (name) => teamNameProblem(t, name),
                  run: (name) => teams.renameTeam(teamId, name),
                ),
                child: Text(t.teamRename),
              ),
            OutlinedButton(
              key: const ValueKey('leaveTeam'),
              onPressed: isOnlyOwner ? null : () => _leave(context, team),
              child: Text(t.teamLeave),
            ),
            if (leads)
              OutlinedButton(
                key: const ValueKey('deleteTeam'),
                style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                onPressed: () => _delete(context, team),
                child: Text(t.teamDelete),
              ),
          ],
        ),
      ],
    ];
  }

  Future<void> _leave(BuildContext context, SharedTeam team) async {
    final t = AppLocalizations.of(context);
    final unsent = team.vaults.values.fold(0, (count, shared) => count + shared.waitingChanges);
    final left = await showTeamAction(
      context,
      title: t.teamLeaveTitle(team.team.name),
      confirm: t.teamLeave,
      danger: true,
      body: (_) => Text(
        [t.teamLeaveBody, if (unsent > 0) t.teamUnsent(unsent)].join('\n\n'),
        style: const TextStyle(height: 1.45),
      ),
      run: ({required losses}) => teams.leave(teamId),
    );
    if (left && context.mounted) closeRouteOf<void>(context);
  }

  Future<void> _delete(BuildContext context, SharedTeam team) async {
    final t = AppLocalizations.of(context);
    final deleted = await showTeamAction(
      context,
      title: t.teamDeleteTitle(team.team.name),
      confirm: t.teamDelete,
      danger: true,
      body: (_) => Text(t.teamDeleteBody, style: const TextStyle(height: 1.45)),
      run: ({required losses}) => teams.deleteTeam(teamId),
    );
    if (deleted && context.mounted) closeRouteOf<void>(context);
  }
}

class _AddButton extends StatelessWidget {
  const _AddButton({required this.name, required this.label, required this.onPressed});

  final String name;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: OutlinedButton.icon(
        key: ValueKey(name),
        icon: const Icon(Icons.add_rounded, size: 18),
        label: Text(label),
        onPressed: onPressed,
      ),
    ),
  );
}

class _VaultCard extends StatelessWidget {
  const _VaultCard({required this.teams, required this.team, required this.vaultId});

  final Teams teams;
  final SharedTeam team;
  final String vaultId;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final problem = team.vaultProblems[vaultId];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ItemCard(
        tapKey: ValueKey('teamVault-$vaultId'),
        icon: Icons.group_outlined,
        title: nameOfVault(t, team, vaultId),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.teamYourRole(roleName(t, team.roleIn(vaultId)))),
            if (team.noticesIn(vaultId).isNotEmpty) Text(t.teamVaultNeedsKey, style: TextStyle(color: c.danger)),
            if (problem != null) Text(vaultProblemText(t, problem), style: TextStyle(color: c.danger)),
          ],
        ),
        trailing: const Padding(padding: EdgeInsetsDirectional.only(end: 8), child: Icon(Icons.chevron_right_rounded)),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => TeamVaultPage(teams: teams, teamId: team.id, vaultId: vaultId),
          ),
        ),
      ),
    );
  }
}

class _RolesToGive extends StatelessWidget {
  const _RolesToGive({required this.teams, required this.team, required this.account});

  final Teams teams;
  final SharedTeam team;
  final String account;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final roles = [
      for (final MapEntry(key: vault, value: role) in team.rolesToGive[account]!.entries)
        '${nameOfVault(t, team, vault)}: ${roleName(t, role)}',
    ];
    return _Unfinished(
      text: [t.teamRolesRemain(personName(t, teams, team, account)), ...roles].join('\n'),
      name: 'giveRoles-$account',
      action: t.teamGiveRoles,
      run: ({required losses}) => teams.giveChosenRoles(team.id, account),
    );
  }
}

class _Unfinished extends StatelessWidget {
  const _Unfinished({required this.text, required this.name, required this.action, required this.run});

  final String text;
  final String name;
  final String action;
  final TeamAction run;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NoticeBox(icon: Icons.warning_amber_rounded, color: context.colors.danger, text: text),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: ValueKey(name),
            onPressed: () => showTeamAction(context, title: action, run: run),
            child: Text(action),
          ),
        ),
      ],
    ),
  );
}
