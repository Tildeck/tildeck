import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../teams/teams.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'file_texts.dart';
import 'team_people.dart' show personName;
import 'vault_switcher.dart';

String personText(AppLocalizations t, Teams teams, String account) =>
    joinedNames([personName(t, teams, null, account)]);

String peopleText(AppLocalizations t, Teams teams, Iterable<String> accounts) =>
    {for (final account in accounts) personText(t, teams, account)}.join(', ');

String sharedVaultText(AppLocalizations t, SharedVault? vault) =>
    joinedNames([vault == null ? t.unnamedVault : vaultNameOf(t, vault)]);

String? stoppedTeamsText(AppLocalizations t, TeamsState state) => switch (state) {
  TeamsState.off => t.teamOff,
  TeamsState.unavailable => t.teamUnavailable,
  TeamsState.unreadable => t.teamUnreadable,
  TeamsState.otherKeysOnServer => t.teamOtherKeysOnServer,
  TeamsState.otherAccountOnServer => t.teamOtherAccount,
  TeamsState.on || TeamsState.unknown => null,
};

Future<bool> confirmTeamStep(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) {
      final c = context.colors;
      return AlertDialog(
        scrollable: true,
        title: Text(title),
        content: SizedBox(width: 420, child: Text(body)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(AppLocalizations.of(context).cancel)),
          FilledButton(
            key: const ValueKey('teamStepConfirm'),
            style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.page),
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}
