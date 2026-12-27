import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../teams/shared_team.dart';
import '../teams/team_event.dart';
import '../teams/teams.dart';
import 'account_page.dart' show momentText;
import 'item_card.dart';
import 'team_action.dart';
import 'team_people.dart';

class ReceivedInvitationCard extends StatelessWidget {
  const ReceivedInvitationCard({super.key, required this.teams, required this.invitation});

  final Teams teams;
  final api.ReceivedInvitation invitation;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final person = invitation.invitedBy.email;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ItemCard(
        key: ValueKey('received-${invitation.id}'),
        icon: Icons.mark_email_unread_outlined,
        title: invitation.teamName,
        subtitle: Text(
          invitation.accepted
              ? t.teamAcceptedWaits(person)
              : t.teamInvitedBy(person, momentText(t, invitation.expiresAt)),
        ),
        trailing: invitation.accepted
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.only(start: 8, end: 8),
                child: FilledButton(
                  key: ValueKey('accept-${invitation.id}'),
                  onPressed: () => _accept(context),
                  child: Text(t.teamAccept),
                ),
              ),
      ),
    );
  }

  Future<void> _accept(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final inviter = invitation.invitedBy;
    final compared = await askToCompare(
      context,
      teams: teams,
      account: inviter.accountId,
      address: inviter.email,
      keys: (signing: inviter.signingKey, receiving: inviter.receivingKey),
      title: t.teamAcceptTitle(invitation.teamName),
      intro: t.teamAcceptIntro(inviter.email),
      without: t.teamAcceptWithout,
    );
    if (compared == null || !context.mounted) return;
    await showTeamAction(
      context,
      title: t.teamAcceptTitle(invitation.teamName),
      run: ({required losses}) => teams.accept(invitation, compared: compared),
      after: () => (
        title: t.teamAcceptedTitle,
        body: Column(
          key: const ValueKey('acceptedNowWait'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.teamAcceptedBody(inviter.email), style: const TextStyle(height: 1.45)),
            if (teams.ownSecurityNumber case final number?) ...[const SizedBox(height: 14), OwnSecurityNumber(number)],
          ],
        ),
      ),
    );
  }
}

class SentInvitationCard extends StatelessWidget {
  const SentInvitationCard({super.key, required this.teams, required this.team, required this.invitation});

  final Teams teams;
  final SharedTeam team;
  final api.SentInvitation invitation;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final accepted = invitation.acceptedBy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ItemCard(
        key: ValueKey('sent-${invitation.id}'),
        icon: accepted == null ? Icons.outgoing_mail : Icons.mark_email_read_outlined,
        title: invitation.email,
        latinTitle: true,
        subtitle: Text(accepted == null ? t.teamSentUntil(momentText(t, invitation.expiresAt)) : t.teamSentAccepted),
        trailing: accepted == null || !mayChange(teams, team)
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.only(start: 8, end: 8),
                child: FilledButton(
                  key: ValueKey('add-${invitation.id}'),
                  onPressed: () => _add(context, accepted),
                  child: Text(t.addAction),
                ),
              ),
      ),
    );
  }

  Future<void> _add(BuildContext context, api.MemberKeysView accepted) async {
    final t = AppLocalizations.of(context);
    final person = invitation.email;
    final compared = await askToCompare(
      context,
      teams: teams,
      account: accepted.accountId,
      address: person,
      keys: (signing: accepted.signingKey, receiving: accepted.receivingKey),
      title: t.teamAddTitle(person),
      intro: t.teamAddIntro(person),
      without: t.teamAddWithout,
    );
    if (compared == null || !context.mounted) return;
    final roles = <String, TeamRole>{...?team.rolesToGive[accepted.accountId]};
    final vaults = [
      for (final id in team.vaults.keys)
        if (mayManage(teams, team, id)) id,
    ];
    await showTeamAction(
      context,
      title: t.teamAddTitle(person),
      confirm: t.addAction,
      body: (_) => vaults.isEmpty
          ? Text(t.teamNoVaults)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(t.teamChooseRoles(person), style: const TextStyle(height: 1.45)),
                const SizedBox(height: 16),
                for (final id in vaults)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: RoleField(
                      name: 'role-$id',
                      label: nameOfVault(t, team, id),
                      role: roles[id],
                      onChanged: (role) => role == null ? roles.remove(id) : roles[id] = role,
                    ),
                  ),
                const RoleExplanations(),
              ],
            ),
      run: ({required losses}) => teams.addMember(invitation, roles: roles, compared: compared),
    );
  }
}

Future<void> inviteToTeam(BuildContext context, Teams teams, SharedTeam team) {
  final t = AppLocalizations.of(context);
  return showTeamField(
    context,
    title: t.teamInviteTitle(team.team.name),
    label: t.emailLabel,
    help: t.teamInviteHelp,
    confirm: t.teamInvite,
    isAddress: true,
    run: (address) => teams.invite(team.id, address),
  );
}
