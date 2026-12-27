import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../teams/shared_team.dart';
import '../teams/teams.dart';
import '../theme.dart';
import 'account_page.dart' show syncProblemText;
import 'form_section.dart';
import 'item_card.dart';
import 'team_action.dart';
import 'team_invitations.dart';
import 'team_notice_texts.dart';
import 'team_notices.dart';
import 'team_page.dart';
import 'team_people.dart';
import 'vault_screen.dart' show NoticeBox;

class TeamsPage extends StatelessWidget {
  const TeamsPage({super.key, required this.teams, required this.onAccount});

  final Teams teams;
  final VoidCallback onAccount;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([teams, teams.vault, teams.engine]),
    builder: (context, _) => TeamFrame(title: AppLocalizations.of(context).teamTitle, children: _content(context)),
  );

  List<Widget> _content(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final isOn = teams.vault.account != null && teams.state == TeamsState.on;
    final hasTeams = teams.teams.isNotEmpty || teams.unopened.isNotEmpty;
    return [
      EndedAccessNotice(teams: teams),
      Text(t.teamIntro, style: TextStyle(color: c.muted, height: 1.5)),
      ..._state(context),
      if (isOn && teams.received.isNotEmpty) ...[
        FormSectionTitle(t.teamReceived),
        for (final invitation in teams.received) ReceivedInvitationCard(teams: teams, invitation: invitation),
      ],
      if (isOn || hasTeams) FormSectionTitle(t.teamYours),
      for (final team in teams.teams) _TeamCard(teams: teams, team: team),
      for (final MapEntry(key: id, value: problem) in teams.unopened.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: NoticeBox(
            key: ValueKey('unopened-$id'),
            icon: Icons.warning_amber_rounded,
            color: c.danger,
            text: t.teamUnopened(teamProblemText(t, problem)),
          ),
        ),
      if (isOn) ...[
        if (!hasTeams)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(t.teamNone, style: TextStyle(color: c.muted, height: 1.45)),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const ValueKey('newTeam'),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(t.teamNew),
            onPressed: () => showTeamField(
              context,
              title: t.teamNew,
              label: t.teamNameLabel,
              help: t.teamNameHelp,
              confirm: t.create,
              problemWith: (name) => teamNameProblem(t, name),
              run: teams.createTeam,
            ),
          ),
        ),
        FormSectionTitle(t.teamYourNumber),
        if (teams.ownSecurityNumber case final number?) ...[
          Text(t.teamYourNumberHelp, style: TextStyle(color: c.muted, height: 1.45)),
          const SizedBox(height: 12),
          OwnSecurityNumber(number),
        ] else
          Text(t.teamNumberLater, style: TextStyle(color: c.muted, height: 1.45)),
      ],
    ];
  }

  Future<void> _removeOtherAccount(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final sure = await confirmTeamStep(
      context,
      title: t.teamOtherAccountRemove,
      body: t.teamOtherAccountRemoveBody,
      action: t.teamNoticeRemoveHere,
    );
    if (sure) await teams.removeCopiesOfOtherAccount();
  }

  List<Widget> _state(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final account = teams.vault.account;
    Widget notice(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 18),
      child: NoticeBox(key: const ValueKey('teamsState'), icon: icon, color: c.brand, text: text),
    );
    if (account == null) {
      return [
        notice(Icons.cloud_sync_outlined, t.teamNeedsAccount),
        const SizedBox(height: 14),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('teamOpenAccount'),
            onPressed: onAccount,
            child: Text(t.teamOpenAccount),
          ),
        ),
      ];
    }
    final stopped = stoppedTeamsText(t, teams.state) ?? '';
    return switch (teams.state) {
      TeamsState.on => const [],
      TeamsState.off => [notice(Icons.pause_circle_outline_rounded, stopped)],
      TeamsState.unavailable || TeamsState.unreadable => [notice(Icons.system_update_alt_rounded, stopped)],
      TeamsState.otherKeysOnServer => [notice(Icons.gpp_maybe_outlined, stopped)],
      TeamsState.otherAccountOnServer => [
        notice(Icons.gpp_maybe_outlined, stopped),
        const SizedBox(height: 14),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('removeOtherAccount'),
            onPressed: () => _removeOtherAccount(context),
            child: Text(t.teamOtherAccountRemove),
          ),
        ),
      ],
      TeamsState.unknown => [
        if (syncProblemText(t, teams.engine.problem, account) case final problem?)
          notice(Icons.cloud_off_rounded, problem)
        else
          Padding(
            key: const ValueKey('teamsLoading'),
            padding: const EdgeInsets.only(top: 18),
            child: Row(
              children: [
                const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 12),
                Expanded(child: Text(t.teamLoading)),
              ],
            ),
          ),
      ],
    };
  }
}

class _TeamCard extends StatelessWidget {
  const _TeamCard({required this.teams, required this.team});

  final Teams teams;
  final SharedTeam team;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final facts = [
      if (team.isOwner) t.teamOwner,
      t.teamPeopleCount(team.team.members.length),
      t.teamVaultCount(team.vaults.length),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ItemCard(
        tapKey: ValueKey('team-${team.id}'),
        icon: Icons.groups_outlined,
        title: team.team.name,
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(facts.join(' · ')),
            if (team.problem != null) Text(t.teamStoppedMark, style: TextStyle(color: context.colors.danger)),
          ],
        ),
        trailing: const Padding(padding: EdgeInsetsDirectional.only(end: 8), child: Icon(Icons.chevron_right_rounded)),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => TeamPage(teams: teams, teamId: team.id),
          ),
        ),
      ),
    );
  }
}
