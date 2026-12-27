import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../teams/shared_team.dart';
import '../teams/team_event.dart';
import '../teams/team_store.dart';
import '../teams/teams.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'file_texts.dart';
import 'kept_entries_page.dart';
import 'restored_team_page.dart';
import 'team_action.dart' show leftOutText, teamErrorText;
import 'team_notice_texts.dart';
import 'vault_screen.dart' show ErrorLine;

class TeamNotices extends StatelessWidget {
  const TeamNotices({super.key, required this.teams, required this.team});

  final Teams teams;
  final SharedTeam team;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: teams,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _noticesOf(teams, team),
    ),
  );
}

class TeamAttentionLine extends StatelessWidget {
  const TeamAttentionLine({super.key, required this.teams, required this.onOpen});

  final Teams teams;
  final ValueChanged<SharedTeam> onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: teams,
    builder: (context, _) {
      final team = teams.teams.where((team) => _noticesOf(teams, team).isNotEmpty).firstOrNull;
      if (team == null) return const SizedBox.shrink();
      final c = context.colors;
      return Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 6),
        child: Material(
          color: c.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          child: ListTile(
            key: const ValueKey('teamAttention'),
            dense: true,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.danger.withValues(alpha: 0.4)),
            ),
            leading: Icon(Icons.warning_amber_rounded, color: c.danger),
            title: Text(
              AppLocalizations.of(context).teamNoticeAttention,
              style: TextStyle(color: c.ink, fontWeight: FontWeight.w600),
            ),
            trailing: Icon(Icons.chevron_right_rounded, color: c.muted),
            onTap: () => onOpen(team),
          ),
        ),
      );
    },
  );
}

class EndedAccessNotice extends StatelessWidget {
  const EndedAccessNotice({super.key, required this.teams});

  final Teams teams;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: teams,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final ended = teams.ended;
      if (ended.isEmpty) return const SizedBox.shrink();
      return _NoticeCard(
        name: 'ended',
        icon: Icons.group_off_outlined,
        title: t.teamNoticeEndedTitle,
        lines: [for (final one in ended) _endedText(t, one), t.teamNoticeEndedCopies],
        actions: [(key: 'forgetEnded', label: t.teamNoticeOk, main: false, run: (_) => teams.forgetEnded())],
      );
    },
  );

  static String _endedText(AppLocalizations t, EndedAccess ended) {
    final team = joinedNames([ended.team]);
    final vault = joinedNames([if (ended.vault case final name? when name.isNotEmpty) name else t.unnamedVault]);
    final what = switch (ended.why) {
      EndOfAccess.teamDeleted => t.teamNoticeEndedTeamDeleted(team),
      EndOfAccess.takenOffTeam => t.teamNoticeEndedTakenOffTeam(team),
      EndOfAccess.vaultDeleted => t.teamNoticeEndedVaultDeleted(team, vault),
      EndOfAccess.takenOffVault => t.teamNoticeEndedTakenOffVault(team, vault),
    };
    return [what, if (ended.droppedChanges > 0) t.teamNoticeEndedDropped(ended.droppedChanges)].join(' ');
  }
}

class _TeamsStoppedNotice extends StatelessWidget {
  const _TeamsStoppedNotice(this.state);

  final TeamsState state;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return _NoticeCard(
      name: state.name,
      icon: Icons.pause_circle_outline_rounded,
      title: t.teamsStopped,
      lines: [?stoppedTeamsText(t, state)],
    );
  }
}

List<Widget> _noticesOf(Teams teams, SharedTeam team) => [
  if (teams.state != TeamsState.on && teams.state != TeamsState.unknown) _TeamsStoppedNotice(teams.state),
  if (team.problem case final problem?)
    _TeamProblemNotice(teams, team, problem)
  else ...[
    for (final MapEntry(key: vault, value: problem) in team.vaultProblems.entries)
      _VaultProblemNotice(teams, team, vault, problem),
    for (final vault in team.vaults.values)
      if (vault.status == VaultStatus.unlocked) ...[
        if (vault.takesChanges) ...[
          for (final notice in team.noticesIn(vault.vaultId))
            if (notice.accountId == team.account) _EndingAccessNotice(vault, staysAsReader: notice.staysAsReader),
          if (team.removedPeopleWithKeyOf(vault.vaultId) case final people when people.isNotEmpty)
            _RemovedPeopleNotice(teams, team, vault, people),
        ],
        if (vault.kept.isNotEmpty) _KeptNotice(teams, vault),
        if (vault.refused.isNotEmpty) _RefusedNotice(vault),
        if (vault.droppedChanges > 0) _DroppedNotice(vault),
      ],
  ],
];

class _TeamProblemNotice extends StatelessWidget {
  const _TeamProblemNotice(this.teams, this.team, this.problem);

  final Teams teams;
  final SharedTeam team;
  final TeamProblem problem;

  Future<void> _remove(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final sure = await confirmTeamStep(
      context,
      title: t.teamNoticeRemoveTitle(joinedNames([team.team.name])),
      body: [t.teamNoticeRemoveBody, if (_mayCopy) t.teamNoticeCopyFirst].join(' '),
      action: t.teamNoticeRemove,
    );
    if (sure) await teams.removeFromDevice(team.id);
  }

  bool get _mayCopy => team.vaults.values.any((vault) => vault.takesChanges);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final (title, what) = switch (problem) {
      TeamProblem.serverWentBack => (t.teamNoticeWentBackTitle, t.teamNoticeWentBack),
      TeamProblem.brokenList => (t.teamNoticeBrokenTitle, t.teamNoticeBroken),
      TeamProblem.otherKeysOfMember => (t.teamNoticeOtherKeysTitle, t.teamNoticeOtherKeys),
      TeamProblem.addedBySomeoneElse => (t.teamNoticeAddedByOtherTitle, t.teamNoticeAddedByOther),
      TeamProblem.needsNewerApp => (t.teamNoticeNewerAppTitle, t.teamNoticeNewerApp),
      TeamProblem.notOnServer => (t.teamNoticeNotOnServerTitle, t.teamNoticeNotOnServer),
    };
    final passes = problem == TeamProblem.serverWentBack || problem == TeamProblem.needsNewerApp;
    return _NoticeCard(
      name: problem.name,
      icon: problem == TeamProblem.needsNewerApp ? Icons.system_update_alt_rounded : Icons.warning_amber_rounded,
      title: title,
      lines: [what, t.teamNoticeStopped, if (!passes && _mayCopy) t.teamNoticeCopyFirst],
      actions: [
        if (problem == TeamProblem.serverWentBack)
          (
            key: 'reviewRestored',
            label: t.teamNoticeReview,
            main: true,
            run: (context) => showRestoredTeam(context, teams, team),
          ),
        if (problem == TeamProblem.notOnServer)
          (key: 'removeTeam', label: t.teamNoticeRemove, main: false, run: _remove),
      ],
    );
  }
}

class _VaultProblemNotice extends StatelessWidget {
  const _VaultProblemNotice(this.teams, this.team, this.vaultId, this.problem);

  final Teams teams;
  final SharedTeam team;
  final String vaultId;
  final SharedVaultProblem problem;

  Future<void> _remove(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final sure = await confirmTeamStep(
      context,
      title: t.teamNoticeRemoveTitle(sharedVaultText(t, team.vaults[vaultId])),
      body: t.teamNoticeRemoveVaultBody,
      action: t.teamNoticeRemoveHere,
    );
    if (sure) await teams.removeVaultFromDevice(team.id, vaultId);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final copy = team.vaults[vaultId], name = sharedVaultText(t, copy);
    final (title, what) = switch (problem) {
      SharedVaultProblem.otherKey => (t.teamNoticeVaultKeyTitle(name), t.teamNoticeVaultKey),
      SharedVaultProblem.notOnServer => (t.teamNoticeVaultGoneTitle(name), t.teamNoticeVaultGone),
      SharedVaultProblem.full => (t.teamNoticeVaultFullTitle(name), t.teamNoticeVaultFull),
    };
    return _NoticeCard(
      name: '${problem.name}-$vaultId',
      icon: problem == SharedVaultProblem.full ? Icons.inventory_2_outlined : Icons.warning_amber_rounded,
      title: title,
      lines: [
        what,
        if (problem == SharedVaultProblem.notOnServer && (copy?.takesChanges ?? false)) t.teamNoticeCopyFirst,
      ],
      actions: [
        if (problem == SharedVaultProblem.notOnServer && copy != null && team.roleIn(vaultId) == null)
          (key: 'removeVault-$vaultId', label: t.teamNoticeRemoveHere, main: false, run: _remove),
      ],
    );
  }
}

class _EndingAccessNotice extends StatelessWidget {
  const _EndingAccessNotice(this.vault, {required this.staysAsReader});

  final SharedVault vault;
  final bool staysAsReader;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return _NoticeCard(
      name: 'ending-${vault.vaultId}',
      icon: Icons.group_off_outlined,
      title: t.teamNoticeEndingTitle(sharedVaultText(t, vault)),
      lines: [staysAsReader ? t.teamNoticeEndingReader : t.teamNoticeEnding],
    );
  }
}

class _RemovedPeopleNotice extends StatelessWidget {
  const _RemovedPeopleNotice(this.teams, this.team, this.vault, this.people);

  final Teams teams;
  final SharedTeam team;
  final SharedVault vault;
  final Set<String> people;

  bool _isListed(String person) => team.roleIn(vault.vaultId, person) != null;

  bool get _mayRemove =>
      vault.role == TeamRole.manager && (team.isOwner || !people.any((person) => team.team.owners.contains(person)));

  bool _wasOutOfTeam(String person) => switch (team.beforeRestores.lastOrNull?.team) {
    final before? => before.knownKeys.containsKey(person) && !before.members.containsKey(person),
    null => false,
  };

  Future<void> _giveNewKey(AcceptedLosses losses) async {
    for (final person in people) {
      if (team.isOwner && team.team.members.containsKey(person) && _wasOutOfTeam(person)) {
        await teams.removeMember(team.id, person, losses: losses);
      } else if (_isListed(person)) {
        if (team.team.owners.contains(person)) await teams.endOwnership(team.id, person);
        await teams.setRole(team.id, vault.vaultId, person, null, losses: losses);
      }
    }
    if (team.removedPeopleWithKeyOf(vault.vaultId).isNotEmpty) {
      await teams.replaceKey(team.id, vault.vaultId, losses: losses);
    }
  }

  Future<void> _giveNewKeyOnceSure(BuildContext context) async {
    final t = AppLocalizations.of(context);
    if (people.any(_isListed) &&
        !await confirmTeamStep(
          context,
          title: t.teamNoticeRemoveAgainTitle(peopleText(t, teams, people)),
          body: t.teamNoticeRemoveAgainBody,
          action: t.teamNoticeRemoveAgain,
        )) {
      return;
    }
    final losses = <String, int>{};
    while (true) {
      try {
        return await _giveNewKey(losses);
      } on EntriesWouldBeLeftOut catch (e) {
        if (!context.mounted ||
            !await confirmTeamStep(
              context,
              title: t.teamNoticeLeftOutTitle(e.count),
              body: leftOutText(t, e),
              action: t.teamGoOnWithout,
            )) {
          return;
        }
        losses[e.vaultId] = e.count;
      }
    }
  }

  Future<void> _letStay(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final sure = await confirmTeamStep(
      context,
      title: t.teamNoticeLetStayTitle(peopleText(t, teams, people)),
      body: t.teamNoticeLetStayBody,
      action: t.teamNoticeLetStay,
    );
    if (sure) await teams.letStay(team.id, vault.vaultId, people);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final listed = people.any(_isListed);
    return _NoticeCard(
      name: 'stillHasKey-${vault.vaultId}',
      icon: Icons.key_off_outlined,
      title: t.teamNoticeStillHasKeyTitle(sharedVaultText(t, vault)),
      lines: [
        t.teamNoticeStillHasKey(peopleText(t, teams, people)),
        if (!_mayRemove)
          t.teamNoticeStillHasKeyAsk
        else
          listed ? t.teamNoticeStillHasKeyRemove : t.teamNoticeStillHasKeyNew,
      ],
      actions: [
        (key: 'letStay-${vault.vaultId}', label: t.teamNoticeLetStay, main: false, run: _letStay),
        if (_mayRemove)
          (
            key: 'giveNewKey-${vault.vaultId}',
            label: listed ? t.teamNoticeRemoveAgain : t.teamNoticeNewKey,
            main: true,
            run: _giveNewKeyOnceSure,
          ),
      ],
    );
  }
}

class _KeptNotice extends StatelessWidget {
  const _KeptNotice(this.teams, this.vault);

  final Teams teams;
  final SharedVault vault;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return _NoticeCard(
      name: 'kept-${vault.vaultId}',
      icon: Icons.difference_outlined,
      title: t.teamNoticeKeptTitle(vault.kept.length, sharedVaultText(t, vault)),
      lines: [t.teamNoticeKept],
      actions: [
        (
          key: 'openKept-${vault.vaultId}',
          label: t.teamNoticeKeptOpen,
          main: true,
          run: (context) => showKeptEntries(context, teams, vault),
        ),
      ],
    );
  }
}

class _RefusedNotice extends StatelessWidget {
  const _RefusedNotice(this.vault);

  final SharedVault vault;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return _NoticeCard(
      name: 'refused-${vault.vaultId}',
      icon: Icons.gpp_bad_outlined,
      title: t.teamNoticeRefusedTitle(vault.refused.length, sharedVaultText(t, vault)),
      lines: [t.teamNoticeRefused],
    );
  }
}

class _DroppedNotice extends StatelessWidget {
  const _DroppedNotice(this.vault);

  final SharedVault vault;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return _NoticeCard(
      name: 'dropped-${vault.vaultId}',
      icon: Icons.edit_off_outlined,
      title: t.teamNoticeDroppedTitle(vault.droppedChanges, sharedVaultText(t, vault)),
      lines: [t.teamNoticeDropped],
      actions: [
        (
          key: 'forgetDropped-${vault.vaultId}',
          label: t.teamNoticeOk,
          main: false,
          run: (_) => vault.forgetDroppedChanges(),
        ),
      ],
    );
  }
}

typedef _NoticeAction = ({String key, String label, bool main, Future<void> Function(BuildContext context) run});

class _NoticeCard extends StatefulWidget {
  _NoticeCard({
    required String name,
    required this.icon,
    required this.title,
    required this.lines,
    this.actions = const [],
  }) : super(key: ValueKey('teamNotice-$name'));

  final IconData icon;
  final String title;
  final List<String> lines;
  final List<_NoticeAction> actions;

  @override
  State<_NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<_NoticeCard> {
  bool _busy = false;
  String? _error;

  Future<void> _run(_NoticeAction action) async {
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action.run(context);
    } catch (e) {
      if (mounted) setState(() => _error = teamErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Color.alphaBlend(c.danger.withValues(alpha: 0.06), c.panel),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(widget.icon, color: c.danger),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.title,
                  style: TextStyle(color: c.ink, fontWeight: FontWeight.w700, fontSize: 16),
                ),
                for (final line in widget.lines) ...[
                  const SizedBox(height: 5),
                  Text(
                    line,
                    style: TextStyle(color: c.muted, fontSize: context.shape.text(13.5), height: 1.4),
                  ),
                ],
                ErrorLine(_error, key: const ValueKey('teamNoticeError')),
                if (widget.actions.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final action in widget.actions)
                        if (action.main)
                          FilledButton(
                            key: ValueKey(action.key),
                            onPressed: _busy ? null : () => _run(action),
                            child: Text(action.label),
                          )
                        else
                          OutlinedButton(
                            key: ValueKey(action.key),
                            onPressed: _busy ? null : () => _run(action),
                            child: Text(action.label),
                          ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
