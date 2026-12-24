import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../vault/models.dart';
import '../vault/vault.dart';

class ChosenSignIn {
  const ChosenSignIn(this.login, {this.key, this.identity});

  final LoginDetails login;
  final KeyEntry? key;
  final IdentityEntry? identity;
}

class UnsavedHost {
  const UnsavedHost(this.host, {this.key});

  final HostEntry host;
  final KeyEntry? key;

  UnsavedHost signingInAs(ChosenSignIn chosen) {
    final ChosenSignIn(:login, key: savedKey, :identity) = chosen;
    if (identity != null) {
      return UnsavedHost(
        host.copyWith(username: '', password: () => null, keyId: () => null, identityId: () => identity.id),
      );
    }
    final withKey = login.privateKey != null;
    return UnsavedHost(
      host.copyWith(
        username: login.username,
        auth: withKey ? HostAuth.key : HostAuth.password,
        password: () => withKey || (login.password ?? '').isEmpty ? null : login.password,
        keyId: () => withKey ? savedKey?.id ?? host.keyId : null,
        identityId: () => null,
      ),
      key: withKey && savedKey == null ? key : null,
    );
  }

  Future<void> save(Vault vault) => vault.putAll([?key, host.copyWith(createdAt: DateTime.now())]);
}

final _unsaved = Expando<UnsavedHost>();

void rememberUnsaved(ConnectionTarget target, UnsavedHost host) => _unsaved[target] = host;

ConnectionTarget signingInAs(ConnectionTarget target, ChosenSignIn chosen, {String? via}) {
  final next = target.signingInWith(chosen.login, via: via);
  if (_unsaved[target] case final unsaved?) {
    final atTarget = via == null || via == target.label;
    rememberUnsaved(next, atTarget ? unsaved.signingInAs(chosen) : unsaved);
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
