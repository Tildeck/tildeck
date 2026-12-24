import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../vault/models.dart';
import '../vault/vault.dart';

class UnsavedHost {
  const UnsavedHost(this.host, {this.key});

  final HostEntry host;
  final KeyEntry? key;

  Future<void> save(Vault vault) => vault.putAll([?key, host.copyWith(createdAt: DateTime.now())]);
}

final _unsaved = Expando<UnsavedHost>();

void rememberUnsaved(ConnectionTarget target, UnsavedHost host) => _unsaved[target] = host;

ConnectionTarget withTypedPassword(ConnectionTarget target, String password) {
  final next = target.copyWith(password: password);
  if (_unsaved[target] case final unsaved?) {
    final host = unsaved.host.copyWith(password: () => password.isEmpty ? null : password);
    rememberUnsaved(next, UnsavedHost(host, key: unsaved.key));
  }
  return next;
}

void offerToSaveWhenConnected(BuildContext context, Vault vault, TerminalSession session) {
  if (_unsaved[session.target] == null) return;
  late final VoidCallback offer;
  offer = () {
    if (session.state != SessionState.connected) return;
    session.removeListener(offer);
    final unsaved = _unsaved[session.target];
    _unsaved[session.target] = null;
    if (unsaved == null || !context.mounted || vault.status != VaultStatus.unlocked) return;
    final t = AppLocalizations.of(context);
    final host = unsaved.host;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('offerToSave'),
          duration: const Duration(seconds: 12),
          persist: false,
          content: Text(host.password == null ? t.offerSaveHost(host.label) : t.offerSaveHostPassword(host.label)),
          action: SnackBarAction(
            label: t.save,
            onPressed: () {
              if (vault.status == VaultStatus.unlocked) unsaved.save(vault);
            },
          ),
        ),
      );
  };
  session.addListener(offer);
}
