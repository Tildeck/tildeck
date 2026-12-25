import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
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
final _savedAs = Expando<String>();

String? hostIdOf(TerminalSession session) => session.target.hostId ?? _savedAs[session];

void copySavedHost(TerminalSession from, TerminalSession to) => _savedAs[to] = _savedAs[from];

void rememberUnsaved(ConnectionTarget target, UnsavedHost host) => _unsaved[target] = host;

ConnectionTarget signingInAs(ConnectionTarget target, ChosenSignIn chosen, {String? via}) {
  final next = target.signingInWith(chosen.login, via: via);
  if (_unsaved[target] case final unsaved?) {
    final atTarget = via == null || via == target.label;
    rememberUnsaved(next, atTarget ? unsaved.signingInAs(chosen) : unsaved);
  }
  return next;
}

class SaveOffer extends StatefulWidget {
  const SaveOffer({super.key, required this.vault, required this.session});

  final Vault vault;
  final TerminalSession session;

  @override
  State<SaveOffer> createState() => _SaveOfferState();
}

class _SaveOfferState extends State<SaveOffer> {
  void _answer({required bool save}) {
    final target = widget.session.target;
    if (_unsaved[target] case final unsaved? when save) {
      _savedAs[widget.session] = unsaved.host.id;
      unsaved.save(widget.vault);
    }
    setState(() => _unsaved[target] = null);
    widget.session.panel?.focus();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final host = _unsaved[widget.session.target]?.host;
      if (host == null || widget.session.state != SessionState.connected) return const SizedBox.shrink();
      final t = AppLocalizations.of(context);
      final c = context.colors;
      return Material(
        key: const ValueKey('offerToSave'),
        color: c.surface,
        shape: Border(bottom: BorderSide(color: c.line)),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 4, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  host.password == null ? t.offerSaveHost(host.label) : t.offerSaveHostPassword(host.label),
                  style: TextStyle(color: c.ink, fontSize: context.shape.text(13.5), height: 1.35),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(key: const ValueKey('saveOffered'), onPressed: () => _answer(save: true), child: Text(t.save)),
              IconButton(
                key: const ValueKey('dismissOffer'),
                tooltip: t.close,
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: () => _answer(save: false),
              ),
            ],
          ),
        ),
      );
    },
  );
}
