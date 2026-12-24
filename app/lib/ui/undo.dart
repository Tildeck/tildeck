import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/models.dart';
import '../vault/vault.dart';

void showUndo(BuildContext context, String message, Future<void> Function() undo) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        persist: false,
        action: SnackBarAction(label: AppLocalizations.of(context).undo, onPressed: undo),
      ),
    );
}

Future<void> deleteWithUndo(BuildContext context, Vault vault, VaultEntry entry, String message) async {
  await vault.delete(entry.id);
  if (context.mounted) showUndo(context, message, () => vault.put(entry));
}
