import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../teams/shared_team.dart';
import '../teams/team_crypto.dart';
import '../teams/team_event.dart';
import '../teams/teams.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'asks_before_closing.dart' show closeRouteOf;
import 'form_section.dart';
import 'item_card.dart';
import 'page_or_dialog.dart';
import 'team_action.dart';
import 'vault_screen.dart' show NoticeBox;
import 'vault_switcher.dart' show vaultNameOf, withVaultBadge;

bool mayChange(Teams teams, SharedTeam team) =>
    teams.vault.account != null && teams.state == TeamsState.on && team.problem == null && !team.isOver;

bool mayGiveNewKey(Teams teams, SharedTeam team, String vault) =>
    mayChange(teams, team) &&
    team.roleIn(vault) == TeamRole.manager &&
    !team.noticesIn(vault).any((notice) => notice.accountId == team.account) &&
    (team.vaults[vault]?.status == VaultStatus.unlocked || team.vaultProblems[vault] == SharedVaultProblem.otherKey);

bool mayManage(Teams teams, SharedTeam team, String vault) =>
    mayGiveNewKey(teams, team, vault) && team.vaultProblems[vault] != SharedVaultProblem.otherKey;

String personName(AppLocalizations t, Teams teams, SharedTeam? team, String account) =>
    team?.person(account)?.email ??
    (account == teams.account ? teams.vault.account?.email : null) ??
    teams.contact(account)?.addresses.firstOrNull ??
    t.teamUnknownPerson;

String nameOfVault(AppLocalizations t, SharedTeam team, String vault) => switch (team.vaults[vault]) {
  final shared? => vaultNameOf(t, shared),
  null => t.unnamedVault,
};

String roleName(AppLocalizations t, TeamRole? role) => switch (role) {
  TeamRole.reader => t.teamRoleReader,
  TeamRole.editor => t.teamRoleEditor,
  TeamRole.manager => t.teamRoleManager,
  null => t.teamRoleNone,
};

List<String> membersInOrder(AppLocalizations t, Teams teams, SharedTeam team) {
  final names = {for (final account in team.team.members.keys) account: personName(t, teams, team, account)};
  int rank(String account) => team.team.owners.contains(account) ? 0 : 1;
  return names.keys.toList()..sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    return byRank != 0 ? byRank : names[a]!.compareTo(names[b]!);
  });
}

class SecurityNumber extends StatelessWidget {
  const SecurityNumber(this.number, {super.key});

  final String number;

  static const _groupsInLine = 4;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final groups = number.split(' ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.cardLine),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          [
            for (var start = 0; start < groups.length; start += _groupsInLine)
              groups.skip(start).take(_groupsInLine).join(' '),
          ].join('\n'),
          key: const ValueKey('securityNumber'),
          textDirection: TextDirection.ltr,
          style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 18, height: 1.6),
        ),
      ),
    );
  }
}

class OwnSecurityNumber extends StatelessWidget {
  const OwnSecurityNumber(this.number, {super.key});

  final String number;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SecurityNumber(number),
      CopyButton(name: 'copySecurityNumber', text: number),
    ],
  );
}

class CopyButton extends StatelessWidget {
  const CopyButton({super.key, required this.name, required this.text});

  final String name;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: ValueKey(name),
        icon: const Icon(Icons.copy_rounded, size: 18),
        label: Text(t.copy),
        onPressed: () {
          Clipboard.setData(ClipboardData(text: text));
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.copied)));
        },
      ),
    );
  }
}

class NumberToCompare extends StatelessWidget {
  const NumberToCompare({
    super.key,
    required this.teams,
    required this.account,
    required this.address,
    required this.keys,
  });

  final Teams teams;
  final String account;
  final String address;
  final PublicMemberKeys keys;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final contact = teams.contact(account);
    final otherAddresses = {...?contact?.addresses}..remove(address);
    final isAddressOfAnother = teams.vault.teamContacts.any(
      (entry) => entry.ownAccount == teams.account && entry.account != account && entry.address == address,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SecurityNumber(teams.securityNumberOf(account, keys)),
        const SizedBox(height: 12),
        if (contact?.compared ?? false)
          Row(
            key: const ValueKey('numberCompared'),
            children: [
              Icon(Icons.verified_user_outlined, size: 18, color: c.success),
              const SizedBox(width: 8),
              Expanded(child: Text(t.teamCompared)),
            ],
          )
        else
          Text(t.teamCompareHow(address), style: TextStyle(color: c.muted, height: 1.45)),
        for (final warning in [
          if (otherAddresses.isNotEmpty) t.teamOtherAddresses(otherAddresses.join(', ')),
          if (isAddressOfAnother) t.teamAddressOfAnother,
        ]) ...[
          const SizedBox(height: 12),
          NoticeBox(icon: Icons.warning_amber_rounded, color: c.danger, text: warning),
        ],
      ],
    );
  }
}

Future<bool?> askToCompare(
  BuildContext context, {
  required Teams teams,
  required String account,
  required String address,
  required PublicMemberKeys keys,
  required String title,
  required String intro,
  required String without,
}) => showDialog<bool>(
  context: context,
  builder: (context) {
    final t = AppLocalizations.of(context);
    final isCompared = teams.contact(account)?.compared ?? false;
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(intro, style: const TextStyle(height: 1.45)),
              const SizedBox(height: 14),
              NumberToCompare(teams: teams, account: account, address: address, keys: keys),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('compareCancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(t.cancel),
        ),
        if (!isCompared)
          TextButton(
            key: const ValueKey('compareWithout'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(without),
          ),
        FilledButton(
          key: const ValueKey('compareMatches'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(isCompared ? t.continueButton : t.teamMatches),
        ),
      ],
    );
  },
);

class RoleExplanations extends StatelessWidget {
  const RoleExplanations({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (role, help) in [
          (t.teamRoleReader, t.teamReaderHelp),
          (t.teamRoleEditor, t.teamEditorHelp),
          (t.teamRoleManager, t.teamManagerHelp),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$role: ',
                    style: TextStyle(color: c.ink, fontWeight: FontWeight.w700),
                  ),
                  TextSpan(text: help),
                ],
              ),
              style: TextStyle(color: c.muted, fontSize: 13, height: 1.4),
            ),
          ),
        Text(t.teamOwnPasswords, style: TextStyle(color: c.muted, fontSize: 13, height: 1.4)),
      ],
    );
  }
}

class RoleField extends StatelessWidget {
  const RoleField({super.key, required this.name, required this.label, required this.role, required this.onChanged});

  final String name;
  final String label;
  final TeamRole? role;
  final ValueChanged<TeamRole?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return DropdownButtonFormField<TeamRole?>(
      key: ValueKey(name),
      initialValue: role,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        for (final choice in [null, ...TeamRole.values])
          DropdownMenuItem(value: choice, child: Text(roleName(t, choice))),
      ],
      onChanged: onChanged,
    );
  }
}

typedef LostAccess = ({List<SharedVault> vaults, bool couldEdit, List<SharedVault> keyNoLongerHeldIn});

LostAccess accessOf(
  SharedTeam team,
  Iterable<String> accounts, {
  String? inVault,
  Set<String> stayingAsReaders = const {},
}) {
  final leaving = accounts.where((account) => !stayingAsReaders.contains(account));
  final lost = [
    for (final MapEntry(key: id, value: shared) in team.vaults.entries)
      if ((inVault == null || inVault == id) && accounts.any((account) => team.roleIn(id, account) != null)) shared,
  ];
  return (
    vaults: lost,
    couldEdit: lost.any(
      (shared) =>
          accounts.any((account) => (team.roleIn(shared.vaultId, account) ?? TeamRole.reader) != TeamRole.reader),
    ),
    keyNoLongerHeldIn: [
      for (final shared in lost)
        if (leaving.any((account) => team.roleIn(shared.vaultId, account) != null)) shared,
    ],
  );
}

class LostAccessWarning extends StatelessWidget {
  const LostAccessWarning({super.key, required this.person, required this.lost});

  final String person;
  final LostAccess lost;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Column(
      key: const ValueKey('lostAccess'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.teamLosesAccess(lost.vaults.length, person), style: const TextStyle(height: 1.45)),
        const SizedBox(height: 8),
        for (final vault in lost.vaults)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Icon(Icons.group_outlined, size: 18, color: c.brand),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(vaultNameOf(t, vault), style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        NoticeBox(
          icon: Icons.warning_amber_rounded,
          color: c.danger,
          text: [t.teamCouldCopy(person), if (lost.couldEdit) t.teamCouldEdit(person)].join('\n\n'),
        ),
        if (_hostsOf(lost) case final hosts when hosts.isNotEmpty)
          FormFold(
            key: const ValueKey('hostsToChange'),
            icon: Icons.dns_outlined,
            title: t.teamHostsToChange(hosts.length),
            summary: '',
            children: [HostsToChange(lost)],
          ),
        if (_cloudsOf(lost) case final clouds when clouds.isNotEmpty)
          FormFold(
            key: const ValueKey('cloudsToChange'),
            icon: Icons.cloud_outlined,
            title: t.teamCloudsToChange(clouds.length),
            summary: '',
            children: [CloudsToChange(lost)],
          ),
      ],
    );
  }
}

LostAccess _together(LostAccess a, LostAccess b) => (
  vaults: [
    ...{...a.vaults, ...b.vaults},
  ],
  couldEdit: a.couldEdit || b.couldEdit,
  keyNoLongerHeldIn: [
    ...{...a.keyNoLongerHeldIn, ...b.keyNoLongerHeldIn},
  ],
);

List<HostEntry> _hostsOf(LostAccess lost) => [for (final vault in lost.vaults) ...vault.hosts];

List<({SharedVault vault, CloudLinkEntry link})> _cloudsOf(LostAccess lost) => [
  for (final vault in lost.keyNoLongerHeldIn)
    for (final link in vault.cloudLinks) (vault: vault, link: link),
];

class CloudsToChange extends StatelessWidget {
  const CloudsToChange(this.lost, {super.key});

  final LostAccess lost;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.teamChangeCloudKeys, style: const TextStyle(height: 1.45)),
        const SizedBox(height: 12),
        for (final (:vault, :link) in _cloudsOf(lost))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  vault.entry<GroupEntry>(link.groupId)?.name ?? t.noGroup,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                withVaultBadge(
                  vault,
                  Text(link.provider.title, style: TextStyle(color: context.colors.muted, fontSize: 13)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class HostsToChange extends StatelessWidget {
  const HostsToChange(this.lost, {super.key});

  final LostAccess lost;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final hosts = _hostsOf(lost);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final host in hosts)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(host.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    host.host,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(color: c.muted, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        CopyButton(
          name: 'copyHostsToChange',
          text: [for (final host in hosts) '${host.name}\t${host.host}'].join('\n'),
        ),
      ],
    );
  }
}

({String title, Widget body})? afterLostAccess(AppLocalizations t, LostAccess lost) =>
    _hostsOf(lost).isEmpty && _cloudsOf(lost).isEmpty
    ? null
    : (
        title: t.teamAccessEnded,
        body: Column(
          key: const ValueKey('accessEnded'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_hostsOf(lost).isNotEmpty) ...[
              Text(t.teamChangeNow, style: const TextStyle(height: 1.45)),
              const SizedBox(height: 12),
              HostsToChange(lost),
            ],
            if (_cloudsOf(lost).isNotEmpty) CloudsToChange(lost),
          ],
        ),
      );

Future<void> changeRole(BuildContext context, Teams teams, SharedTeam team, String vault, String account) async {
  final t = AppLocalizations.of(context);
  final person = personName(t, teams, team, account);
  final now = team.roleIn(vault, account);
  final ended = accessOf(team, [account], inVault: vault);
  final lowered = accessOf(team, [account], inVault: vault, stayingAsReaders: {account});
  LostAccess lostWith(TeamRole? next) => next == null ? ended : lowered;
  final chosen = ValueNotifier(now), ready = ValueNotifier(false);
  await showTeamAction(
    context,
    title: t.teamRoleTitle(person, nameOfVault(t, team, vault)),
    confirm: t.save,
    ready: ready,
    body: (_) => ValueListenableBuilder(
      valueListenable: chosen,
      builder: (context, role, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          RoleField(
            name: 'role',
            label: person,
            role: role,
            onChanged: (next) {
              chosen.value = next;
              ready.value = next != now;
            },
          ),
          const SizedBox(height: 14),
          if (takesAccessAway(now, role))
            LostAccessWarning(person: person, lost: lostWith(role))
          else
            const RoleExplanations(),
        ],
      ),
    ),
    run: ({required losses}) => teams.setRole(team.id, vault, account, chosen.value, losses: losses),
    after: () => takesAccessAway(now, chosen.value) ? afterLostAccess(t, lostWith(chosen.value)) : null,
  );
}

Future<bool> removePerson(BuildContext context, Teams teams, SharedTeam team, String account) {
  final t = AppLocalizations.of(context);
  final person = personName(t, teams, team, account);
  var lost = accessOf(team, [account]);
  return showTeamAction(
    context,
    title: t.teamRemoveTitle(person),
    confirm: t.teamRemove,
    danger: true,
    body: (_) => lost.vaults.isEmpty ? Text(t.teamRemoveNoVaults) : LostAccessWarning(person: person, lost: lost),
    run: ({required losses}) {
      lost = _together(lost, accessOf(team, [account]));
      return teams.removeMember(team.id, account, losses: losses);
    },
    after: () => afterLostAccess(t, lost),
  );
}

List<Widget> personMarks(BuildContext context, Teams teams, SharedTeam team, String account) {
  final t = AppLocalizations.of(context);
  final c = context.colors;
  final isMe = account == team.account;
  return [
    if (isMe) TeamMark(t.teamYou),
    if (team.team.owners.contains(account)) TeamMark(t.teamOwner),
    if (!isMe && !(teams.contact(account)?.compared ?? false))
      TeamMark(key: ValueKey('notCompared-$account'), t.teamNotCompared, color: c.muted),
    if (goneMark(t, team, account) case final gone?) TeamMark(gone, color: c.danger),
  ];
}

String? goneMark(AppLocalizations t, SharedTeam team, String account) => switch (team.person(account)?.state) {
  api.TeamPersonStateEnum.left => t.teamLeftMark,
  api.TeamPersonStateEnum.disabled => t.teamDisabledMark,
  api.TeamPersonStateEnum.deleted => t.teamDeletedMark,
  _ => null,
};

class PersonCard extends StatelessWidget {
  const PersonCard({super.key, required this.teams, required this.team, required this.account});

  final Teams teams;
  final SharedTeam team;
  final String account;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final roles = [
      for (final MapEntry(key: id, value: shared) in team.vaults.entries)
        if (team.roleIn(id, account) case final role?) '${vaultNameOf(t, shared)}: ${roleName(t, role)}',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ItemCard(
        tapKey: ValueKey('person-$account'),
        icon: Icons.person_outline_rounded,
        title: personName(t, teams, team, account),
        latinTitle: true,
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(spacing: 6, runSpacing: 4, children: personMarks(context, teams, team, account)),
            if (roles.isNotEmpty) ...[const SizedBox(height: 4), Text(roles.join(' · '))],
          ],
        ),
        trailing: team.isOver
            ? null
            : const Padding(padding: EdgeInsetsDirectional.only(end: 8), child: Icon(Icons.chevron_right_rounded)),
        onTap: team.isOver
            ? null
            : () => showPageOrDialog<void>(
                context,
                ({required asDialog}) =>
                    PersonPage(teams: teams, teamId: team.id, account: account, asDialog: asDialog),
              ),
      ),
    );
  }
}

class PersonPage extends StatelessWidget {
  const PersonPage({
    super.key,
    required this.teams,
    required this.teamId,
    required this.account,
    required this.asDialog,
  });

  final Teams teams;
  final String teamId;
  final String account;
  final bool asDialog;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([teams, teams.vault]),
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final team = teams.team(teamId), keys = team?.team.members[account];
      return Scaffold(
        appBar: pageOrDialogBar(
          context,
          team == null || keys == null ? '' : personName(t, teams, team, account),
          asDialog: asDialog,
        ),
        body: team == null || keys == null || team.isOver
            ? EmptyPage(text: t.teamErrorPersonGone)
            : ListView(
                padding: EdgeInsets.fromLTRB(24, 8, 24, 24 + MediaQuery.paddingOf(context).bottom),
                children: _content(context, team, keys),
              ),
      );
    },
  );

  List<Widget> _content(BuildContext context, SharedTeam team, PublicMemberKeys keys) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final isMe = account == team.account, isOwner = team.team.owners.contains(account);
    final mayLead = mayChange(teams, team) && team.isOwner;
    final person = personName(t, teams, team, account);
    final contact = teams.contact(account);
    return [
      Wrap(spacing: 6, runSpacing: 6, children: personMarks(context, teams, team, account)),
      if (goneMark(t, team, account) != null) ...[
        const SizedBox(height: 14),
        NoticeBox(icon: Icons.warning_amber_rounded, color: c.danger, text: t.teamStillHasKey),
      ],
      FormSectionTitle(isMe ? t.teamYourNumber : t.teamNumber),
      if (isMe)
        OwnSecurityNumber(teams.securityNumberOf(account, keys))
      else ...[
        NumberToCompare(teams: teams, account: account, address: person, keys: keys),
        if (contact != null && !contact.compared)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const ValueKey('noteCompared'),
                icon: const Icon(Icons.verified_user_outlined, size: 18),
                label: Text(t.teamMatches),
                onPressed: () =>
                    _noteCompared(context, team.person(account)?.email ?? contact.addresses.firstOrNull ?? '', keys),
              ),
            ),
          ),
      ],
      if (team.vaults.isNotEmpty) FormSectionTitle(t.teamVaults),
      for (final MapEntry(key: id, value: shared) in team.vaults.entries)
        VaultRoleRow(
          name: 'roleIn-$id',
          title: vaultNameOf(t, shared),
          role: team.roleIn(id, account),
          onTap: isMe || isOwner || !mayManage(teams, team, id)
              ? null
              : () => changeRole(context, teams, team, id, account),
        ),
      if (mayLead && (isMe ? team.team.owners.length > 1 : true)) ...[
        const SizedBox(height: 22),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            if (!isOwner && goneMark(t, team, account) == null)
              OutlinedButton(
                key: const ValueKey('makeOwner'),
                onPressed: () => showTeamAction(
                  context,
                  title: t.teamMakeOwnerTitle(person),
                  confirm: t.teamMakeOwner,
                  body: (_) => Text(t.teamMakeOwnerBody, style: const TextStyle(height: 1.45)),
                  run: ({required losses}) => teams.makeOwner(teamId, account),
                ),
                child: Text(t.teamMakeOwner),
              ),
            if (isOwner && team.team.owners.length > 1)
              OutlinedButton(
                key: const ValueKey('endOwnership'),
                onPressed: () => showTeamAction(
                  context,
                  title: t.teamEndOwnershipTitle(person),
                  confirm: t.teamEndOwnership,
                  body: (_) => Text(t.teamEndOwnershipBody, style: const TextStyle(height: 1.45)),
                  run: ({required losses}) => teams.endOwnership(teamId, account),
                ),
                child: Text(t.teamEndOwnership),
              ),
            if (!isMe)
              OutlinedButton(
                key: const ValueKey('removePerson'),
                style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                onPressed: () async {
                  if (await removePerson(context, teams, team, account) && context.mounted) closeRouteOf<void>(context);
                },
                child: Text(t.teamRemove),
              ),
          ],
        ),
      ],
    ];
  }

  Future<void> _noteCompared(BuildContext context, String address, PublicMemberKeys keys) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await teams.noteCompared(account, address, keys);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(teamErrorText(t, e))));
    }
  }
}

class VaultRoleRow extends StatelessWidget {
  const VaultRoleRow({
    super.key,
    required this.name,
    required this.title,
    required this.role,
    required this.onTap,
    this.marks = const [],
    this.isAddress = false,
  });

  final String name;
  final String title;
  final TeamRole? role;
  final VoidCallback? onTap;
  final List<Widget> marks;
  final bool isAddress;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ItemCard(
        tapKey: ValueKey(name),
        icon: isAddress ? Icons.person_outline_rounded : Icons.group_outlined,
        title: title,
        latinTitle: isAddress,
        subtitle: marks.isEmpty ? null : Wrap(spacing: 6, runSpacing: 4, children: marks),
        trailing: Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                roleName(t, role),
                style: TextStyle(color: role == null ? c.muted : c.ink, fontWeight: FontWeight.w600),
              ),
              if (onTap != null) ...[const SizedBox(width: 4), Icon(Icons.edit_outlined, size: 18, color: c.muted)],
            ],
          ),
        ),
        onTap: onTap,
      ),
    );
  }
}
