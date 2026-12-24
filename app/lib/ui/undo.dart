import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/models.dart';
import '../vault/vault.dart';

typedef ShowUndo = void Function(String message, Future<void> Function() undo);

/// Taken before the change: what was deleted may take [context] with it.
ShowUndo undoOf(BuildContext context) {
  final messenger = ScaffoldMessenger.of(context);
  final label = AppLocalizations.of(context).undo;
  return (message, undo) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        persist: false,
        action: SnackBarAction(label: label, onPressed: undo),
      ),
    );
}

Future<void> deleteWithUndo(BuildContext context, Vault vault, VaultEntry entry, String message) async {
  final show = undoOf(context);
  await vault.delete(entry.id);
  show(message, () => vault.put(entry));
}
