import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ppk.dart' show looksLikePpk;
import '../ssh/private_keys.dart';
import '../ssh/quick_target.dart';
import '../ssh/serial.dart';
import '../ssh/serial_settings.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'choice_field.dart';
import 'connect_host.dart';
import 'device_key.dart' show keyLabel;
import 'discovery_page.dart';
import 'file_texts.dart' show startOf;
import 'form_section.dart';
import 'host_avatar.dart';
import 'host_editor_page.dart' show defaultPortOf;
import 'key_editor.dart' show busyLabel, newKeyEntry, privateKeyProblemText;
import 'proxy_editor.dart';
import 'quick_connect.dart' show recentPlaces, savedHostsLike;
import 'serial_fields.dart';

enum _SignInWith { password, key, identity }

class ConnectForm extends StatefulWidget {
  const ConnectForm({
    super.key,
    required this.vault,
    this.recentOf,
    this.address,
    this.protocol = ConnectionProtocol.ssh,
    required this.onConnect,
    this.onFiles,
  });

  final Vault vault;
  final PersonalVault? recentOf;
  final QuickTarget? address;
  final ConnectionProtocol protocol;
  final void Function(ConnectionTarget target) onConnect;
  final void Function(ConnectionTarget target)? onFiles;

  @override
  State<ConnectForm> createState() => _ConnectFormState();
}

class _ConnectFormState extends State<ConnectForm> {
  final _form = GlobalKey<FormState>();
  final _host = TextEditingController();
  final _addressFocus = FocusNode();
  late final _port = TextEditingController(text: '${defaultPortOf(widget.protocol)}');
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();
  var _with = _SignInWith.password;
  late var _protocol = widget.protocol;
  var _serialLine = SerialSettings.usual;
  var _portFromAddress = false;
  var _usernameFromAddress = false;
  String? _keyId;
  String? _identityId;
  String? _proxyId;
  var _jumpHostIds = const <String>[];
  PrivateKeyProblem? _keyProblem;
  var _openingKey = false;
  late final bool _startsInAddress;

  Vault get _vault => widget.vault;
  bool get _ssh => _protocol == ConnectionProtocol.ssh;
  bool get _telnet => _protocol == ConnectionProtocol.telnet;
  bool get _serial => _protocol == ConnectionProtocol.serial;

  @override
  void initState() {
    super.initState();
    final recentOf = widget.recentOf;
    _startsInAddress = Platform.isWindows || recentOf == null || recentPlaces(recentOf).isEmpty;
    _keyId = _vault.keys.firstOrNull?.id;
    _identityId = _vault.identities.firstOrNull?.id;
    if (widget.address case final address?) {
      _host.text = address.host;
      _port.text = '${address.portOrUsual}';
      _username.text = address.username;
      if (address.telnet) _protocol = ConnectionProtocol.telnet;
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

  void _choose(ConnectionProtocol protocol) => setState(() {
    if (_port.text.trim() == '${defaultPortOf(_protocol)}') _port.text = '${defaultPortOf(protocol)}';
    _protocol = protocol;
  });

  void _followAddress(String typed) {
    if (_serial) return;
    final target = QuickTarget.parse(typed);
    if (target?.port != null) {
      _port.text = '${target!.port}';
    } else if (_portFromAddress) {
      _port.text = '${defaultPortOf(_protocol)}';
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
    final pasted = _serial ? null : QuickTarget.parse(_host.text);
    if (pasted == null) return;
    _portFromAddress = _usernameFromAddress = false;
    setState(() {
      if (pasted.isCommand) _protocol = pasted.telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh;
      if (pasted.port != null || pasted.isCommand) _port.text = '${pasted.portOrUsual}';
      if (pasted.username.isNotEmpty) _username.text = pasted.username;
      _host.text = pasted.host;
    });
  }

  Future<void> _submit({bool files = false}) async {
    if (_openingKey) return;
    _spreadPastedAddress();
    setState(() => _keyProblem = null);
    if (!_form.currentState!.validate()) return;
    KeyEntry? pasted;
    if (_ssh && _with == _SignInWith.key && _keyId == null) {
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
      username: _serial ? '' : _username.text.trim(),
      auth: _ssh && _with == _SignInWith.key ? HostAuth.key : HostAuth.password,
      password: _ssh && _with == _SignInWith.password ? _password.text : null,
      keyId: _ssh && _with == _SignInWith.key ? _keyId : null,
      identityId: _ssh && _with == _SignInWith.identity ? _identityId : null,
      protocol: _protocol,
      serial: _serial ? _serialLine : SerialSettings.usual,
      jumpHostId: _serial ? null : _jumpHostIds.lastOrNull,
      earlierJumpHostIds: _serial || _jumpHostIds.isEmpty ? const [] : _jumpHostIds.sublist(0, _jumpHostIds.length - 1),
      proxyId: _serial ? null : _proxyId,
    );
    final target = await connectionTargetFor(
      context,
      _vault,
      host,
      unsavedKey: pasted,
      startup: files ? StartupSnippet.none : StartupSnippet.askForValues,
    );
    if (target == null || !mounted) return;
    _password.clear();
    _passphrase.clear();
    _privateKey.clear();
    (files ? widget.onFiles! : widget.onConnect)(target);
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
                if (widget.recentOf case final vault?)
                  _recent(t, vault)
                else ...[
                  Text(t.newConnectionIntro, style: TextStyle(color: c.muted, height: 1.5)),
                  const SizedBox(height: 18),
                ],
                SegmentedButton<ConnectionProtocol>(
                  key: const ValueKey('quickProtocol'),
                  showSelectedIcon: false,
                  segments: [
                    const ButtonSegment(value: ConnectionProtocol.ssh, label: Text('SSH')),
                    const ButtonSegment(value: ConnectionProtocol.telnet, label: Text('Telnet')),
                    if (serialSupported) ButtonSegment(value: ConnectionProtocol.serial, label: Text(t.serial)),
                  ],
                  selected: {_protocol},
                  onSelectionChanged: (s) => _choose(s.first),
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey('host'),
                        controller: _host,
                        focusNode: _addressFocus,
                        autofocus: _startsInAddress,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        validator: required,
                        onChanged: (typed) => setState(() => _followAddress(typed)),
                        decoration: InputDecoration(
                          labelText: _serial ? t.serialPortLabel : t.addressLabel,
                          hintText: _serial ? 'COM3' : t.quickAddressHint,
                          hintTextDirection: TextDirection.ltr,
                          suffixIcon: _serial
                              ? SerialPortsButton(onSelected: (v) => setState(() => _host.text = v))
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: _serial ? 120 : 96,
                      child: TextFormField(
                        key: const ValueKey('port'),
                        controller: _port,
                        textDirection: TextDirection.ltr,
                        keyboardType: TextInputType.number,
                        validator: (v) {
                          final port = int.tryParse(v?.trim() ?? '');
                          if (_serial) return port == null || port < 1 || port > maxBaudRate ? t.baudRateInvalid : null;
                          return port == null || port < 1 || port > 65535 ? t.portInvalid : null;
                        },
                        decoration: InputDecoration(
                          labelText: _serial ? t.baudRateLabel : t.portLabel,
                          errorMaxLines: 3,
                        ),
                      ),
                    ),
                  ],
                ),
                for (final host in savedHostsLike(_vault, _host.text).take(3)) _savedMatch(t, host),
                if (_ssh)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: TextButton.icon(
                        key: const ValueKey('findOnNetwork'),
                        icon: const Icon(Icons.lan_outlined, size: 18),
                        label: Text(t.findOnNetwork),
                        onPressed: () => showDiscovery(context, _vault, onConnect: _connectTo),
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
                if (_serial)
                  SerialLineFields(settings: _serialLine, onChanged: (v) => setState(() => _serialLine = v))
                else if (_telnet)
                  Text(t.telnetWarning, style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.4))
                else
                  ..._signIn(t, required),
                if (!_serial) const SizedBox(height: 8),
                if (!_serial)
                  FormFold(
                    key: const ValueKey('quickRoute'),
                    icon: Icons.alt_route_rounded,
                    title: t.partRoute,
                    summary: [
                      if (_jumpHostIds.isEmpty)
                        t.directConnection
                      else
                        t.viaHost([for (final id in _jumpHostIds) ?_vault.entry<HostEntry>(id)?.name].join(', ')),
                      if (_jumpHostIds.isEmpty) ?proxyOrRelayName(t, _vault, _proxyId),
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
                if (_ssh && widget.onFiles != null) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    key: const ValueKey('connectFiles'),
                    onPressed: _openingKey ? null : () => _submit(files: true),
                    icon: const Icon(Icons.folder_open_rounded, size: 20),
                    label: Text(t.openFiles),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _connectTo(HostEntry host, {Vault? of}) async {
    final target = await connectionTargetFor(context, of ?? _vault, host);
    if (target != null && mounted) widget.onConnect(target);
  }

  Widget _recent(AppLocalizations t, PersonalVault vault) => ListenableBuilder(
    listenable: vault,
    builder: (context, _) {
      final recent = recentPlaces(vault);
      if (recent.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormSectionTitle(t.recentTitle, first: true),
          for (final (:id, :place, :saved) in recent) _recentTile(t, id, place, saved: saved),
          FormSectionTitle(t.otherAddressTitle),
        ],
      );
    },
  );

  Widget _recentTile(AppLocalizations t, String id, HostPlace place, {required bool saved}) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: c.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.cardLine),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: ValueKey('recent-$id'),
          leading: HostAvatar.of(place.host, size: 32),
          title: Text(
            saved ? place.host.name : place.host.label,
            textDirection: saved ? null : TextDirection.ltr,
            textAlign: startOf(context),
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: context.shape.text(14)),
          ),
          subtitle: Text(
            saved ? withInheritedAddress(place.vault, place.host).label : t.recentNotSaved,
            textDirection: saved ? TextDirection.ltr : null,
            textAlign: startOf(context),
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: c.muted),
          ),
          onTap: () => _connectTo(place.host, of: place.vault),
        ),
      ),
    );
  }

  Widget _savedMatch(AppLocalizations t, HostEntry host) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: c.brand.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          key: ValueKey('savedMatch-${host.id}'),
          dense: true,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          leading: HostAvatar.of(host, size: 32),
          title: Text(
            host.name,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: context.shape.text(14)),
          ),
          subtitle: Text(
            withInheritedAddress(_vault, host).label,
            textDirection: TextDirection.ltr,
            textAlign: startOf(context),
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: c.muted),
          ),
          trailing: Text(t.savedHost, style: TextStyle(color: c.muted, fontSize: 12)),
          onTap: () => _connectTo(host),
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
        options: {for (final k in _vault.keys) k.id: keyLabel(t, k)},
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
