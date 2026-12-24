import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';

Future<bool> confirmDeletingUsed(BuildContext context, Vault vault, Set<String> ids, String name) async {
  final users = namesUsing(vault, ids);
  if (users.isEmpty) return true;
  final t = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t.deleteInUseTitle(name)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t.deleteInUseBody),
              const SizedBox(height: 10),
              for (final user in users)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(user, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('deleteUsed'),
          style: FilledButton.styleFrom(backgroundColor: context.colors.danger),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.deleteAnyway),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
