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

void offerToSaveWhenConnected(BuildContext context, Vault vault, TerminalSession session) {
  final unsaved = _unsaved[session.target];
  if (unsaved == null) return;
  late final VoidCallback offer;
  offer = () {
    if (session.state == SessionState.connecting) return;
    session.removeListener(offer);
    if (session.state != SessionState.connected || !context.mounted) return;
    if (vault.status != VaultStatus.unlocked) return;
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
