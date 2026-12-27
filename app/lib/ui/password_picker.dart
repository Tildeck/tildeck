import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/models.dart';
import 'terminal_suggestions.dart';

Future<void> choosePassword(
  BuildContext context,
  TerminalSession session,
  List<IdentityEntry> identities, {
  bool mayShow = true,
}) async {
  final t = AppLocalizations.of(context);
  final offers = savedPasswords(session, identities);
  final obstacle = offers.isEmpty
      ? t.noSavedPasswords
      : session.draftHasSeveralLines
      ? t.passwordAfterSeveralLines
      : !mayShow && !session.offersPasswords
      ? t.sharedKeyPasswordWhenAsked
      : null;
  if (obstacle != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(obstacle), persist: false));
    return;
  }
  final chosen = await showModalBottomSheet<PasswordOffer>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _PasswordSheet(offers: offers),
  );
  if (chosen == null || !context.mounted) return;
  if (!session.offersPasswords && (!mayShow || !await _agreesToShow(context))) return;
  session.typePassword(chosen.password);
}

Future<bool> _agreesToShow(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) {
        final t = AppLocalizations.of(context);
        return AlertDialog(
          title: Text(t.typePasswordTitle),
          content: Text(t.typePasswordBody),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
            FilledButton(
              key: const ValueKey('confirmTypePassword'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(t.typePassword),
            ),
          ],
        );
      },
    ) ??
    false;

class _PasswordSheet extends StatelessWidget {
  const _PasswordSheet({required this.offers});

  final List<PasswordOffer> offers;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
              child: Text(
                t.savedPasswords,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, offer) in offers.indexed)
                    ListTile(
                      key: ValueKey('savedPassword-$i'),
                      leading: Icon(
                        offer.identity == null ? Icons.dns_outlined : Icons.badge_outlined,
                        color: context.colors.brand,
                      ),
                      title: Text(offer.identity ?? t.passwordOfHost),
                      onTap: () => Navigator.pop(context, offer),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
