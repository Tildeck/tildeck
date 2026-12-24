import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ppk.dart' show looksLikePpk;
import '../ssh/private_keys.dart';
import '../ssh/quick_target.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'choice_field.dart';
import 'connect_host.dart';
import 'form_section.dart';
import 'key_editor.dart' show busyLabel, newKeyEntry, privateKeyProblemText;
import 'proxy_editor.dart';

enum _SignInWith { password, key, identity }

class ConnectForm extends StatefulWidget {
  const ConnectForm({super.key, required this.vault, this.address, required this.onConnect});

  final Vault vault;
  final QuickTarget? address;
  final void Function(ConnectionTarget target) onConnect;

  @override
  State<ConnectForm> createState() => _ConnectFormState();
}

class _ConnectFormState extends State<ConnectForm> {
  final _form = GlobalKey<FormState>();
  final _host = TextEditingController();
  final _addressFocus = FocusNode();
  final _port = TextEditingController(text: '22');
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();
  var _with = _SignInWith.password;
  var _telnet = false;
  var _portFromAddress = false;
  var _usernameFromAddress = false;
  String? _keyId;
  String? _identityId;
  String? _proxyId;
  var _jumpHostIds = const <String>[];
  PrivateKeyProblem? _keyProblem;
  var _openingKey = false;

  Vault get _vault => widget.vault;
  int get _usualPort => _telnet ? 23 : 22;

  @override
  void initState() {
    super.initState();
    _keyId = _vault.keys.firstOrNull?.id;
    _identityId = _vault.identities.firstOrNull?.id;
    if (widget.address case final address?) {
      _host.text = address.host;
      _port.text = '${address.portOrUsual}';
      _username.text = address.username;
    }
    _addressFocus.addListener(() {
      if (!_addressFocus.hasFocus) _spreadPastedAddress();
    });
  }

  @override
  void dispose() {
    for (final c in [_host, _port, _username, _password, _privateKey, _passphrase]) {
      c.dispose();
    }
    _addressFocus.dispose();
    super.dispose();
  }

  void _followAddress(String typed) {
    final target = QuickTarget.parse(typed);
    if (target?.port != null) {
      _port.text = '${target!.port}';
    } else if (_portFromAddress) {
      _port.text = '$_usualPort';
    }
    if (target != null && target.username.isNotEmpty) {
      _username.text = target.username;
    } else if (_usernameFromAddress) {
      _username.clear();
    }
    _portFromAddress = target?.port != null;
    _usernameFromAddress = target?.username.isNotEmpty ?? false;
  }

  void _spreadPastedAddress() {
    final pasted = QuickTarget.parse(_host.text);
    if (pasted == null) return;
    _portFromAddress = _usernameFromAddress = false;
    setState(() {
      if (pasted.isCommand) _telnet = pasted.telnet;
      if (pasted.port != null || pasted.isCommand) _port.text = '${pasted.portOrUsual}';
      if (pasted.username.isNotEmpty) _username.text = pasted.username;
      _host.text = pasted.host;
    });
  }

  Future<void> _submit() async {
    if (_openingKey) return;
    _spreadPastedAddress();
    setState(() => _keyProblem = null);
    if (!_form.currentState!.validate()) return;
    KeyEntry? pasted;
    if (!_telnet && _with == _SignInWith.key && _keyId == null) {
      setState(() => _openingKey = true);
      try {
        pasted = await newKeyEntry(
          _vault,
          name: _host.text.trim(),
          pem: _privateKey.text.trim(),
          passphrase: _passphrase.text,
        );
      } on PrivateKeyException catch (e) {
        _keyProblem = e.problem;
        return;
      } finally {
        if (mounted) setState(() => _openingKey = false);
      }
      if (!mounted) return;
    }
    final port = int.parse(_port.text.trim());
    final host = HostEntry(
      id: _vault.newId(),
      name: _host.text.trim(),
      host: _host.text.trim(),
      port: port,
      ownPort: port != 22,
      username: _username.text.trim(),
      auth: _with == _SignInWith.key ? HostAuth.key : HostAuth.password,
      password: _with == _SignInWith.password && !_telnet ? _password.text : null,
      keyId: _with == _SignInWith.key ? _keyId : null,
      identityId: _with == _SignInWith.identity && !_telnet ? _identityId : null,
      protocol: _telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh,
      jumpHostId: _jumpHostIds.lastOrNull,
      earlierJumpHostIds: _jumpHostIds.isEmpty ? const [] : _jumpHostIds.sublist(0, _jumpHostIds.length - 1),
      proxyId: _proxyId,
    );
    final target = await connectionTargetFor(context, _vault, host, unsavedKey: pasted);
    if (target == null || !mounted) return;
    _password.clear();
    _passphrase.clear();
    _privateKey.clear();
    widget.onConnect(target);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    String? required(String? v) => (v == null || v.trim().isEmpty) ? t.fieldRequired : null;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(t.newConnectionIntro, style: TextStyle(color: c.muted, height: 1.5)),
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey('host'),
                        controller: _host,
                        focusNode: _addressFocus,
                        autofocus: true,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        validator: required,
                        onChanged: _followAddress,
                        decoration: InputDecoration(
                          labelText: t.addressLabel,
                          hintText: t.quickAddressHint,
                          hintTextDirection: TextDirection.ltr,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 96,
                      child: TextFormField(
                        key: const ValueKey('port'),
                        controller: _port,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.number,
                        validator: (v) {
                          final port = int.tryParse(v?.trim() ?? '');
                          return port == null || port < 1 || port > 65535 ? t.portInvalid : null;
                        },
                        decoration: InputDecoration(labelText: t.portLabel, errorMaxLines: 3),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (_telnet)
                  Text(t.telnetWarning, style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.4))
                else
                  ..._signIn(t, required),
                const SizedBox(height: 8),
                FormFold(
                  key: const ValueKey('quickRoute'),
                  icon: Icons.alt_route_rounded,
                  title: t.partRoute,
                  summary: [
                    if (_jumpHostIds.isEmpty)
                      t.directConnection
                    else
                      t.viaHost([for (final id in _jumpHostIds) ?_vault.entry<HostEntry>(id)?.name].join(', ')),
                    ?_vault.entry<ProxyEntry>(_proxyId)?.name,
                  ].join(' · '),
                  children: [
                    JumpHostsField(
                      fieldKey: const ValueKey('jumpHost'),
                      vault: _vault,
                      candidates: jumpCandidatesFor(_vault, null),
                      hops: _jumpHostIds,
                      help: t.jumpHostHelp,
                      onChanged: (hops, {required direct}) => setState(() => _jumpHostIds = hops),
                    ),
                    const SizedBox(height: 14),
                    ProxyField(vault: _vault, value: _proxyId, onChanged: (v) => setState(() => _proxyId = v)),
                  ],
                ),
                const SizedBox(height: 20),
                FilledButton(
                  key: const ValueKey('connect'),
                  onPressed: _openingKey ? null : _submit,
                  child: busyLabel(_openingKey, t.connectButton),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String? _keyProblemText(AppLocalizations t, {required bool ofPassphrase}) {
    final problem = _keyProblem;
    if (problem == null) return null;
    final aboutPassphrase =
        problem == PrivateKeyProblem.passphraseNeeded || problem == PrivateKeyProblem.wrongPassphrase;
    return aboutPassphrase == ofPassphrase
        ? privateKeyProblemText(t, problem, putty: looksLikePpk(_privateKey.text))
        : null;
  }

  List<Widget> _signIn(AppLocalizations t, String? Function(String?) required) => [
    SegmentedButton<_SignInWith>(
      key: const ValueKey('quickSignIn'),
      showSelectedIcon: false,
      segments: [
        ButtonSegment(value: _SignInWith.password, label: Text(t.authPassword)),
        ButtonSegment(value: _SignInWith.key, label: Text(t.keyLabel)),
        if (_vault.identities.isNotEmpty) ButtonSegment(value: _SignInWith.identity, label: Text(t.identityLabel)),
      ],
      selected: {_with},
      onSelectionChanged: (s) => setState(() => _with = s.first),
    ),
    const SizedBox(height: 14),
    if (_with == _SignInWith.identity)
      ChoiceField(
        fieldKey: const ValueKey('quickIdentity'),
        label: t.identityLabel,
        value: _identityId,
        options: {for (final x in _vault.identities) x.id: x.name},
        emptyLabel: t.noIdentity,
        onChanged: (v) => setState(() => _identityId = v),
      )
    else
      TextFormField(
        key: const ValueKey('username'),
        controller: _username,
        textDirection: TextDirection.ltr,
        autocorrect: false,
        validator: required,
        decoration: InputDecoration(labelText: t.usernameLabel),
      ),
    if (_with == _SignInWith.password) ...[
      const SizedBox(height: 14),
      TextFormField(
        key: const ValueKey('password'),
        controller: _password,
        obscureText: true,
        textDirection: TextDirection.ltr,
        onFieldSubmitted: (_) => _submit(),
        decoration: InputDecoration(labelText: t.passwordLabel, helperText: t.passwordMayBeEmpty),
      ),
    ],
    if (_with == _SignInWith.key) ...[
      const SizedBox(height: 14),
      ChoiceField(
        fieldKey: const ValueKey('quickKey'),
        label: t.keyLabel,
        value: _keyId,
        options: {for (final k in _vault.keys) k.id: k.name},
        emptyLabel: t.pasteKey,
        onChanged: (v) => setState(() => _keyId = v),
      ),
      if (_keyId == null) ...[
        const SizedBox(height: 14),
        TextFormField(
          key: const ValueKey('privateKey'),
          controller: _privateKey,
          textDirection: TextDirection.ltr,
          style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
          minLines: 4,
          maxLines: 8,
          autocorrect: false,
          enableSuggestions: false,
          validator: required,
          decoration: InputDecoration(
            labelText: t.privateKeyLabel,
            hintText: t.privateKeyHint,
            alignLabelWithHint: true,
            errorText: _keyProblemText(t, ofPassphrase: false),
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 14),
        TextFormField(
          key: const ValueKey('passphrase'),
          controller: _passphrase,
          obscureText: true,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: t.passphraseLabel, errorText: _keyProblemText(t, ofPassphrase: true)),
        ),
      ],
    ],
  ];
}
