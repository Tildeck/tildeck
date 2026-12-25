import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import 'account_page.dart';
import 'change_email_page.dart';
import 'choice_card.dart';
import 'delete_account_page.dart';
import 'new_recovery_key_page.dart';
import 'relay_agents_page.dart';

class AccountActions extends StatelessWidget {
  const AccountActions({
    super.key,
    required this.services,
    required this.details,
    required this.onlyDeletion,
    required this.onCancelEmailChange,
    required this.onReturn,
  });

  final SyncServices services;
  final AccountDetails details;
  final bool onlyDeletion;
  final VoidCallback onCancelEmailChange;
  final VoidCallback onReturn;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final pendingEmail = onlyDeletion ? null : details.pendingEmail;
    Future<void> open(Widget page) async {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
      onReturn();
    }

    final cards = [
      if (pendingEmail != null)
        _PendingEmail(email: pendingEmail, onCancel: onCancelEmailChange)
      else if (details.emailChangeAvailable && !onlyDeletion)
        ChoiceCard(
          key: const ValueKey('openChangeEmail'),
          icon: Icons.alternate_email_rounded,
          title: t.changeEmailTitle,
          help: t.changeEmailHelp,
          onTap: () => open(ChangeEmailPage(services: services)),
        ),
      if (details.relaysAvailable && !onlyDeletion)
        ChoiceCard(
          key: const ValueKey('openRelayAgents'),
          icon: Icons.lan_outlined,
          title: t.relayAgentsTitle,
          help: t.relayAgentsHelp,
          onTap: () => open(RelayAgentsPage(vault: services.vault)),
        ),
      if (details.changesAccount && !onlyDeletion)
        ChoiceCard(
          key: const ValueKey('openNewRecoveryKey'),
          icon: Icons.key_rounded,
          title: t.newRecoveryKeyTitle,
          help: t.newRecoveryKeyHelp,
          onTap: () => open(NewRecoveryKeyPage(services: services)),
        ),
      if (details.changesAccount)
        ChoiceCard(
          key: const ValueKey('openDeleteAccount'),
          icon: Icons.no_accounts_outlined,
          color: context.colors.danger,
          title: t.deleteAccountTitle,
          help: t.deleteAccountHelp,
          onTap: () => open(DeleteAccountPage(services: services, days: details.deletionDays)),
        ),
    ];
    if (cards.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t.accountActionsTitle,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 16),
          ...cards,
        ],
      ),
    );
  }
}

class _PendingEmail extends StatelessWidget {
  const _PendingEmail({required this.email, required this.onCancel});

  final String email;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.brand),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.mark_email_unread_outlined, color: c.brand),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      email,
                      key: const ValueKey('pendingEmail'),
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      t.emailPendingHelp,
                      style: TextStyle(color: c.muted, fontSize: context.shape.text(13.5), height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const ValueKey('cancelEmailChange'),
              onPressed: onCancel,
              child: Text(t.emailChangeCancel),
            ),
          ),
        ],
      ),
    );
  }
}
