import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/known_hosts.dart' show KnownHost;
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/device_keys.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/own_sign_in.dart';
import '../vault/vault.dart';
import 'device_key.dart';
import 'key_passphrase_dialog.dart';
import 'save_after_connecting.dart';
import 'terminal_panel.dart' show connectProblemText;

Future<ChosenSignIn?> askSignIn(
  BuildContext context,
  Vault vault,
  ConnectionTarget target, {
  String? refused,
  bool sameUser = false,
}) => showDialog<ChosenSignIn>(
  context: context,
  builder: (_) => _SignInForm(vault: vault, target: target, refused: refused, sameUser: sameUser),
);

const signInProblems = {
  ConnectProblem.authFailed,
  ConnectProblem.keyInvalid,
  ConnectProblem.keyPassphraseRequired,
  ConnectProblem.keyPassphraseWrong,
  ConnectProblem.keyGone,
};

bool canSignInAgain(TerminalSession session) =>
    session.isSsh && signInProblems.contains(session.problem) && session.target.hop(session.problemVia) != null;

bool canSignInAnotherWay(TerminalSession session) =>
    canSignInAgain(session) ||
    session.isSsh &&
        session.problem == ConnectProblem.keyNotConfirmed &&
        session.target.hop(session.problemVia) != null;

Future<ConnectionTarget?> signInAgain(
  BuildContext context,
  Vault vault,
  ConnectionTarget target, {
  required ConnectProblem problem,
  required String? via,
  bool sameUser = false,
}) async {
  final hop = target.hop(via);
  if (hop == null) return null;
  final chosen = await askSignIn(
    context,
    vault,
    hop,
    refused: connectProblemText(AppLocalizations.of(context), problem),
    sameUser: sameUser,
  );
  return chosen == null ? null : signingInAs(target, chosen, via: via);
}

enum _How { password, key, identity }

class _SignInForm extends StatefulWidget {
  const _SignInForm({required this.vault, required this.target, required this.sameUser, this.refused});

  final Vault vault;
  final ConnectionTarget target;
  final String? refused;
  final bool sameUser;

  @override
  State<_SignInForm> createState() => _SignInFormState();
}

typedef _Key = ({Vault vault, KeyEntry entry});

class _SignInFormState extends State<_SignInForm> {
  Vault get _vault => widget.vault;
  late final HostPlace? _place = _vault.personal.placeOf(widget.target.hostId);
  late final ({SharedVault vault, HostEntry host})? _hostWithOwnSignIn = switch (_place) {
    (vault: final SharedVault shared, :final host) when signsInAsTheUser(shared, host) => (vault: shared, host: host),
    _ => null,
  };
  late final HostPlace? _hostLeftToTheUser = switch (_place) {
    final place?
        when _hostWithOwnSignIn == null &&
            place.vault is SharedVault &&
            SignIn.of(place.vault, place.host).isLeftToTheUser =>
      place,
    _ => null,
  };
  late final _chosenBefore = switch (_hostWithOwnSignIn) {
    null => null,
    (:final vault, :final host) => vault.personal.ownSignInFor(vault, host.id),
  };
  late final Vault _source = _hostWithOwnSignIn == null ? _vault : _vault.personal;
  late final _keys = <_Key>[
    for (final key in _source.keys) (vault: _source, entry: key),
    if (_hostLeftToTheUser != null)
      for (final key in _vault.personal.keys) (vault: _vault.personal, entry: key),
  ];
  late final _identities = [
    for (final identity in _source.identities)
      if (!widget.sameUser || identity.username == widget.target.username) identity,
  ];
  late final _username = TextEditingController(text: widget.target.username);
  final _password = TextEditingController();
  late final _asksUsername =
      !widget.sameUser && (widget.refused != null || widget.target.username.isEmpty || _hostWithOwnSignIn != null);
  late final _asksHow = widget.refused != null || (widget.target.password == null && !widget.target.usesKey);
  late var _how = _identities.any((identity) => identity.id == _chosenBefore?.identityId)
      ? _How.identity
      : _keys.any((key) => key.entry.id == _chosenBefore?.keyId)
      ? _How.key
      : _How.password;
  late var _key = _keys.where((key) => key.entry.id == _chosenBefore?.keyId).firstOrNull ?? _keys.firstOrNull;
  late String? _identityId =
      (_identities.where((identity) => identity.id == _chosenBefore?.identityId).firstOrNull ?? _identities.firstOrNull)
          ?.id;
  var _save = false;
  String? _usernameError;
  String? _keyError;

  IdentityEntry? get _identity =>
      _how == _How.identity ? _identities.where((identity) => identity.id == _identityId).firstOrNull : null;
  bool get _asksPassword =>
      _asksHow && (_how == _How.password || (_identity?.auth == HostAuth.password && _identity?.password == null));

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  HostEntry? get _hostInOwnVault => _vault is SharedVault ? null : _vault.entry<HostEntry>(widget.target.hostId);

  Future<void> _rememberOwnKey(_Key? key) async {
    if (_hostLeftToTheUser case (
      vault: final SharedVault shared,
      :final host,
    ) when key == null || key.vault != shared) {
      await _vault.personal.rememberOwnKey(shared, host.id, key?.entry.id);
    }
  }

  ({VaultEntry entry, Map<String, Object?> signIn})? _saved(String username) {
    final host = _hostInOwnVault;
    if (host == null) return null;
    if (!_asksHow) return (entry: host, signIn: {'username': username});
    final current = identityUsedBy(_vault, host);
    if (_how == _How.identity) return (entry: host, signIn: {'identity_id': _identityId});
    if (_how == _How.password && current?.auth == HostAuth.password && current?.username == username) {
      return (entry: current!, signIn: {'password': _password.text});
    }
    final unchanged = current == null && username == SignIn.of(_vault, host).username;
    return (
      entry: host,
      signIn: {
        if (!unchanged) 'username': username,
        'auth': _how == _How.key ? HostAuth.key.name : HostAuth.password.name,
        'password': _how == _How.key ? null : _password.text,
        'key_id': _how == _How.key ? _key?.entry.id : null,
        'identity_id': null,
      },
    );
  }

  OwnSignInForSharedHostEntry? _ownChoice(String username, {KeyEntry? key, IdentityEntry? identity}) =>
      switch (_hostWithOwnSignIn) {
        null => null,
        (:final vault, :final host) => OwnSignInForSharedHostEntry(
          id: '',
          ownAccount: vault.account,
          vault: vault.vaultId,
          hostId: host.id,
          username: username,
          identityId: identity?.id,
          keyId: identity == null ? key?.id : null,
          password: _how == _How.password ? _password.text : null,
        ),
      };

  Future<void> _connect() async {
    final identity = _identity;
    final username = identity?.username ?? _username.text.trim();
    if (username.isEmpty) return setState(() => _usernameError = AppLocalizations.of(context).fieldRequired);
    if (!_asksHow) return _sign(username);
    final key = switch (_how) {
      _How.password => null,
      _How.key => _key,
      _How.identity => switch (identity?.auth == HostAuth.key ? _source.entry<KeyEntry>(identity?.keyId) : null) {
        final key? => (vault: _source, entry: key),
        null => null,
      },
    };
    final passphrase = key == null ? null : await keyPassphraseFor(context, key.vault, key.entry);
    if (!mounted || key != null && passphrase == null) return;
    if (key != null && key.entry.deviceKey != null) {
      final state = await DeviceKeys.of(_vault.personal).stateOf(key.entry);
      if (!mounted) return;
      final problem = deviceKeyProblemText(AppLocalizations.of(context), key.entry, state);
      if (problem != null) return setState(() => _keyError = problem);
    }
    _sign(username, key: key, identity: identity, passphrase: passphrase);
  }

  void _sign(String username, {_Key? key, IdentityEntry? identity, String? passphrase}) {
    final keyEntry = key?.entry;
    final target = widget.target;
    var toSave = _save ? _saved(username) : null;
    var remembers = _asksHow;
    void saveOnce(KnownHost _) {
      if (remembers) _rememberOwnKey(key).ignore();
      remembers = false;
      final saving = toSave;
      toSave = null;
      final latest = saving == null ? null : _vault.entry<VaultEntry>(saving.entry.id);
      if (latest != null) _vault.put(latest.changedBy(saving!.signIn)).ignore();
    }

    final password = _asksPassword ? _password.text : identity?.password;
    Navigator.pop(
      context,
      ChosenSignIn(
        _asksHow
            ? LoginDetails(
                username: username,
                password: password,
                privateKey: keyEntry?.privateKey,
                passphrase: passphrase,
                certificate: keyEntry?.certificate,
                signers: [
                  if (keyEntry?.deviceKey != null) deviceKeySigner(AppLocalizations.of(context), key!.vault, keyEntry!),
                ],
                onSignedIn: switch (_ownChoice(username, key: keyEntry, identity: identity)) {
                  null => saveOnce,
                  final choice => keepingOwnSignIn(
                    _vault.personal,
                    choice,
                    sendsPassword: password != null,
                    replacing: _chosenBefore,
                  ),
                },
                ownServerKey: _hostWithOwnSignIn == null ? null : OwnServerKey(_chosenBefore?.serverKey),
              )
            : LoginDetails(
                username: username,
                password: target.password,
                privateKey: target.privateKey,
                passphrase: target.passphrase,
                certificate: target.certificate,
                signers: target.signers,
                onSignedIn: saveOnce,
              ),
        key: keyEntry,
        identity: identity,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final saved = widget.sameUser ? null : _saved(_username.text.trim())?.entry;
    return AlertDialog(
      title: Text(t.signInTo),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.target.label,
                textDirection: TextDirection.ltr,
                textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                style: TextStyle(color: c.muted, fontFamily: 'JetBrainsMono', fontSize: 13),
              ),
              if (widget.refused case final refused?) ...[
                const SizedBox(height: 8),
                Text(refused, style: TextStyle(color: c.danger)),
              ],
              if (_asksHow && (_keys.isNotEmpty || _identities.isNotEmpty)) ...[
                const SizedBox(height: 14),
                SegmentedButton<_How>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: _How.password, label: Text(t.passwordLabel)),
                    if (_keys.isNotEmpty) ButtonSegment(value: _How.key, label: Text(t.keyLabel)),
                    if (_identities.isNotEmpty) ButtonSegment(value: _How.identity, label: Text(t.identityLabel)),
                  ],
                  selected: {_how},
                  onSelectionChanged: (s) => setState(() {
                    _how = s.first;
                    _keyError = null;
                  }),
                ),
              ],
              if (_asksUsername && _how != _How.identity) ...[
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('signInUsername'),
                  controller: _username,
                  autofocus: widget.target.username.isEmpty,
                  autocorrect: false,
                  textDirection: TextDirection.ltr,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) => setState(() => _usernameError = null),
                  onSubmitted: _asksPassword ? null : (_) => _connect(),
                  decoration: InputDecoration(labelText: t.usernameLabel, errorText: _usernameError),
                ),
              ],
              if (_how == _How.key) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<_Key>(
                  key: const ValueKey('signInKey'),
                  initialValue: _key,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: t.keyLabel,
                    errorText: _keyError,
                    errorMaxLines: 6,
                    contentPadding: context.shape.choicePadding,
                  ),
                  items: [
                    for (final k in _keys)
                      DropdownMenuItem(
                        value: k,
                        child: Text(
                          k.vault == _source ? keyLabel(t, k.entry) : t.ownKeyForSharedHost(keyLabel(t, k.entry)),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() {
                    _key = v;
                    _keyError = null;
                  }),
                ),
              ],
              if (_how == _How.identity) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  key: const ValueKey('signInIdentity'),
                  initialValue: _identityId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: t.identityLabel,
                    errorText: _keyError,
                    errorMaxLines: 6,
                    contentPadding: context.shape.choicePadding,
                  ),
                  items: [
                    for (final i in _identities)
                      DropdownMenuItem(
                        value: i.id,
                        child: Text('${i.name} (${i.username})', overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => setState(() {
                    _identityId = v;
                    _keyError = null;
                  }),
                ),
              ],
              if (_asksPassword) ...[
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('askPassword'),
                  controller: _password,
                  obscureText: true,
                  autofocus: widget.target.username.isNotEmpty,
                  textDirection: TextDirection.ltr,
                  onSubmitted: (_) => _connect(),
                  decoration: InputDecoration(labelText: t.passwordLabel),
                ),
              ],
              if (saved != null) ...[
                const SizedBox(height: 6),
                SwitchListTile(
                  key: const ValueKey('saveSignIn'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(saved is IdentityEntry ? t.saveSignInToIdentity(saved.name) : t.saveSignInToHost),
                  subtitle: Text(t.saveSignInHelp, style: TextStyle(color: c.muted, fontSize: 12.5)),
                  value: _save,
                  onChanged: (v) => setState(() => _save = v),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('signInConnect'), onPressed: _connect, child: Text(t.connectButton)),
      ],
    );
  }
}
