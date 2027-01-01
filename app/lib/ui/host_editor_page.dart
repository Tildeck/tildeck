import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/quick_target.dart';
import '../ssh/serial.dart';
import '../ssh/serial_settings.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/host_os.dart';
import '../theme.dart';
import '../vault/host_folders.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/tags.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'choice_field.dart';
import 'draft_editing.dart';
import 'editor_panel.dart';
import 'form_section.dart';
import 'group_dialogs.dart';
import 'host_actions.dart' show offerIdentityToHostsLikeIt;
import 'host_avatar.dart';
import 'host_look.dart';
import 'identities_page.dart';
import 'key_field.dart';
import 'mosh_fields.dart';
import 'proxy_editor.dart';
import 'saved_password_field.dart';
import 'serial_fields.dart';
import 'session_fields.dart';
import 'tags.dart';
import 'terminal_font_fields.dart';
import 'username_field.dart';

export 'session_fields.dart' show terminalTypes;

int defaultPortOf(ConnectionProtocol protocol) => switch (protocol) {
  ConnectionProtocol.ssh || ConnectionProtocol.local => 22,
  ConnectionProtocol.telnet => 23,
  ConnectionProtocol.serial => defaultBaudRate,
};

class _UnfinishedHost {
  const _UnfinishedHost(this.draft, {required this.madeOver, required this.port, required this.env});

  final HostEntry draft;
  final HostEntry? madeOver;
  final String port;
  final String env;
}

final _unfinishedHosts = Expando<_UnfinishedHost>();

_UnfinishedHost? _unfinishedIn(Vault vault) => switch (_unfinishedHosts[vault]) {
  final kept? when kept.madeOver == null || vault.entry<HostEntry>(kept.draft.id) != null => kept,
  _ => null,
};

HostEntry? unfinishedHost(Vault vault) => _unfinishedIn(vault)?.draft;

void _keepUntilClosed(Vault vault, _UnfinishedHost unfinished) {
  late final VoidCallback forget;
  forget = () {
    _unfinishedHosts[vault] = null;
    vault.beforeClosing.remove(forget);
  };
  _unfinishedHosts[vault] = unfinished;
  vault.beforeClosing.add(forget);
}

Future<void> showHostEditor(BuildContext context, Vault vault, HostEntry host) =>
    showEditor(context, ({onDone, guard}) => HostEditorPage(vault: vault, host: host, onDone: onDone, guard: guard));

Future<void> showNewHostEditor(BuildContext context, Vault vault, {HostEntry? template}) => showEditor(
  context,
  ({onDone, guard}) => HostEditorPage(vault: vault, template: template, onDone: onDone, guard: guard),
);

class HostEditorPage extends StatefulWidget {
  const HostEditorPage({
    super.key,
    required this.vault,
    this.host,
    this.template,
    this.onVault,
    this.onDone,
    this.guard,
  });

  final Vault vault;
  final HostEntry? host;
  final HostEntry? template;
  final ValueChanged<Vault>? onVault;
  final VoidCallback? onDone;
  final EditorGuard? guard;

  @override
  State<HostEditorPage> createState() => _HostEditorPageState();
}

class _HostEditorPageState extends State<HostEditorPage> with DraftEditing<HostEditorPage, HostEntry> {
  final _form = GlobalKey<FormState>();
  final _addressFocus = FocusNode();
  final _sessionPart = ExpansibleController();
  final _protocolPart = ExpansibleController();
  final _name = TextEditingController();
  final _group = TextEditingController();
  final _host = TextEditingController();
  final _port = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _telnetPort = TextEditingController();
  final _telnetUsername = TextEditingController();
  final _telnetPassword = TextEditingController();
  final _notes = TextEditingController();
  final _env = TextEditingController();
  String? _keyId;
  String? _identityId;
  String? _startupSnippetId;
  String? _proxyId;
  var _jumpHostIds = const <String>[];
  var _direct = false;
  var _tags = const <String>[];
  bool? _agentForwarding;
  bool? _allowOldAlgorithms;
  bool? _ownSignIn;
  String? _terminalType;
  TerminalCharset? _charset;
  HostOs? _os;
  HostTint? _tint;
  bool? _backspaceIsCtrlH;
  String? _terminalTheme;
  String? _terminalFont;
  double? _terminalFontSize;
  var _protocol = ConnectionProtocol.ssh;
  var _alsoTelnet = false;
  var _opensWithTelnet = false;
  bool? _mosh;
  String? _moshCommand;
  var _serialLine = SerialSettings.usual;
  DateTime? _createdAt;

  List<TextEditingController> get _texts => [
    _name,
    _group,
    _host,
    _port,
    _username,
    _password,
    _telnetPort,
    _telnetUsername,
    _telnetPassword,
    _notes,
    _env,
  ];

  bool get _telnet => _protocol == ConnectionProtocol.telnet;
  bool get _serial => _protocol == ConnectionProtocol.serial;
  bool get _ssh => _protocol == ConnectionProtocol.ssh;

  @override
  Vault get vault => widget.vault;

  @override
  late final String entryId = widget.host?.id ?? widget.template?.id ?? _unfinished?.draft.id ?? vault.newId();

  late final _UnfinishedHost? _unfinished = widget.template == null
      ? switch (_unfinishedIn(vault)) {
          final kept? when widget.host == null || widget.host!.id == kept.draft.id => kept,
          _ => null,
        }
      : null;

  @override
  String get draftName => _name.text.trim();

  @override
  VoidCallback? get onPanelDone => widget.onDone;

  @override
  EditorGuard? get guard => widget.guard;

  @override
  void initState() {
    super.initState();
    final unfinished = _unfinished;
    final template = widget.template;
    final startsBlank = template == null || template.host.isEmpty;
    final prefilled = unfinished == null
        ? (startsBlank ? null : template)
        : onLatest(vault, unfinished.draft, opened: unfinished.madeOver);
    fillFrom(widget.host ?? (startsBlank ? template : null));
    startEditing();
    if (prefilled != null) fillFrom(prefilled);
    if (unfinished != null) {
      if (prefilled?.port == _notAPort) _port.text = unfinished.port;
      if (prefilled?.env.containsKey(unreadableEnv.keys.single) ?? false) _env.text = unfinished.env;
      _unfinishedHosts[vault] = null;
    }
    for (final text in _texts) {
      text.addListener(draftChanged);
    }
    _addressFocus.addListener(_spreadPastedAddress);
    if (prefilled != null) WidgetsBinding.instance.addPostFrameCallback((_) => draftChanged());
    if (widget.host == null && _host.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addressFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    super.dispose();
    for (final text in _texts) {
      text.dispose();
    }
    _addressFocus.dispose();
  }

  @override
  void fillFrom(HostEntry? entry) {
    final host = entry ?? HostEntry(id: entryId, name: '', host: '', username: '');
    _name.text = host.name == host.host ? '' : host.name;
    _group.text = host.group;
    _host.text = host.host;
    _port.text = !host.isSerial && host.port == defaultPortOf(host.protocol) && !host.ownPort ? '' : '${host.port}';
    _username.text = host.username;
    _password.text = host.password ?? '';
    _telnetPort.text = switch (host.telnet) {
      TelnetAccess(:final port, :final ownPort) when ownPort || port != 23 => '$port',
      _ => '',
    };
    _telnetUsername.text = host.telnet?.username ?? '';
    _telnetPassword.text = host.telnet?.password ?? '';
    _notes.text = host.notes;
    _env.text = formatEnv(host.env);
    _keyId = host.auth == HostAuth.key ? host.keyId : null;
    _identityId = host.identityId;
    _startupSnippetId = host.noStartupSnippet ? ChoiceField.none : host.startupSnippetId;
    _proxyId = host.noProxy ? ChoiceField.none : host.proxyId;
    _jumpHostIds = host.jumpHostIds;
    _direct = host.noJumpHost;
    _tags = host.tags;
    _agentForwarding = host.agentForwarding;
    _allowOldAlgorithms = host.allowOldAlgorithms;
    _ownSignIn = host.ownSignIn;
    _terminalType = host.terminalType;
    _charset = host.charset;
    _backspaceIsCtrlH = host.backspaceIsCtrlH;
    _os = host.os;
    _tint = host.tint;
    _terminalTheme = host.terminalTheme;
    _terminalFont = host.terminalFont;
    _terminalFontSize = host.terminalFontSize;
    _protocol = host.protocol;
    _alsoTelnet = host.telnet != null;
    _opensWithTelnet = host.opensWithTelnet;
    _mosh = host.mosh;
    _serialLine = host.serial;
    _moshCommand = host.moshCommand;
    _createdAt = entry == null || widget.host == null ? entry?.createdAt ?? DateTime.now() : entry.createdAt;
  }

  QuickTarget? get _pastedAddress {
    if (_serial) return null;
    final pasted = QuickTarget.parse(_host.text);
    return pasted != null && (pasted.isCommand || pasted.username.isNotEmpty || pasted.port != null) ? pasted : null;
  }

  void _spreadPastedAddress() {
    final pasted = _pastedAddress;
    if (_addressFocus.hasFocus || pasted == null) return;
    change(() {
      if (pasted.telnet) _protocol = ConnectionProtocol.telnet;
      if (pasted.port != null || pasted.telnet) _port.text = '${pasted.port ?? ''}';
      if (pasted.username.isNotEmpty) _username.text = pasted.username;
      _host.text = pasted.host;
    });
  }

  static const _notAPort = -1;

  int get _typedPort {
    final text = _port.text.trim();
    return text.isEmpty ? defaultPortOf(_protocol) : int.tryParse(text) ?? _notAPort;
  }

  bool get _portIsValid {
    final port = _pastedAddress?.port ?? _typedPort;
    return port >= 1 && port <= (_serial ? maxBaudRate : 65535);
  }

  @override
  HostEntry get draft {
    final pasted = _pastedAddress;
    final protocol = pasted?.telnet == true ? ConnectionProtocol.telnet : _protocol;
    final ssh = protocol == ConnectionProtocol.ssh;
    final address = pasted?.host ?? _host.text.trim();
    final password = _password.text.isEmpty ? null : _password.text;
    final group = canonicalGroup(_group.text);
    final takesGroupKey = _keyId == null && password == null && GroupSettings.of(vault, group).keyId?.value != null;
    return HostEntry(
      id: entryId,
      name: draftName.isEmpty ? address : draftName,
      group: group,
      host: address,
      port: pasted == null ? _typedPort : pasted.port ?? (pasted.telnet ? 23 : _typedPort),
      ownPort: pasted?.port != null || _port.text.trim().isNotEmpty,
      username: _serial
          ? ''
          : (pasted?.username ?? '').isEmpty
          ? _username.text.trim()
          : pasted!.username,
      auth: ssh && (_keyId != null || takesGroupKey) ? HostAuth.key : HostAuth.password,
      password: _serial ? null : password,
      keyId: ssh ? _keyId : null,
      protocol: protocol,
      telnet: ssh && _alsoTelnet
          ? TelnetAccess(
              port: portIn(_telnetPort) ?? 23,
              ownPort: portIn(_telnetPort) != null,
              username: _telnetUsername.text.trim(),
              password: _telnetPassword.text.isEmpty ? null : _telnetPassword.text,
            )
          : null,
      opensWithTelnet: ssh && _alsoTelnet && _opensWithTelnet,
      mosh: ssh ? _mosh : null,
      moshCommand: ssh ? _moshCommand : null,
      serial: _serial ? _serialLine : SerialSettings.usual,
      startupSnippetId: ChoiceField.idOf(_startupSnippetId),
      noStartupSnippet: _startupSnippetId == ChoiceField.none,
      tags: _tags,
      env: parseEnv(_env.text) ?? unreadableEnv,
      agentForwarding: _agentForwarding,
      allowOldAlgorithms: ssh ? _allowOldAlgorithms : null,
      ownSignIn: ssh ? _ownSignIn : null,
      identityId: ssh ? _identityId : null,
      jumpHostId: _serial ? null : _jumpHostIds.lastOrNull,
      earlierJumpHostIds: _serial || _jumpHostIds.isEmpty ? const [] : _jumpHostIds.sublist(0, _jumpHostIds.length - 1),
      noJumpHost: _direct,
      proxyId: _serial ? null : ChoiceField.idOf(_proxyId),
      noProxy: _proxyId == ChoiceField.none,
      notes: _notes.text.trim(),
      terminalType: _terminalType,
      charset: _charset,
      backspaceIsCtrlH: _backspaceIsCtrlH,
      os: _os,
      tint: _tint,
      terminalTheme: _terminalTheme,
      terminalFont: _terminalFont,
      terminalFontSize: _terminalFontSize,
      createdAt: _createdAt,
    );
  }

  bool get _telnetIsValid => !_ssh || !_alsoTelnet || isPortOrEmpty(_telnetPort);

  @override
  bool get draftIsValid =>
      _host.text.trim().isNotEmpty && _portIsValid && _telnetIsValid && parseEnv(_env.text) != null;

  @override
  Set<String> get filledInByTheApp => const {'os'};

  @override
  void keepUnfinished(HostEntry draft) => _keepUntilClosed(
    vault,
    _UnfinishedHost(draft, madeOver: vault.entry<HostEntry>(entryId), port: _port.text, env: _env.text),
  );

  @override
  void showInvalidFields() {
    if (parseEnv(_env.text) == null) _sessionPart.expand();
    if (!_telnetIsValid) _protocolPart.expand();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _form.currentState?.validate();
      if (_host.text.trim().isEmpty) _addressFocus.requestFocus();
    });
  }

  String _missing(AppLocalizations t) => _host.text.trim().isEmpty
      ? t.addressMissing
      : !_portIsValid || !_telnetIsValid
      ? t.portMissing
      : t.envInvalid;

  void _choosePort(ConnectionProtocol protocol) {
    final followsProtocol = _port.text.trim().isEmpty || _port.text.trim() == '${defaultPortOf(_protocol)}';
    if (followsProtocol) _port.text = protocol == ConnectionProtocol.serial ? '${defaultPortOf(protocol)}' : '';
    _protocol = protocol;
  }

  Widget _title(AppLocalizations t) {
    if (widget.host == null) return Text(t.addHost);
    if (!context.shape.layered) return Text(t.editHost);
    final host = draft;
    return Row(
      children: [
        HostAvatar.of(host, size: 28),
        const SizedBox(width: 10),
        Flexible(child: Text(host.name.isEmpty ? t.editHost : host.name, overflow: TextOverflow.ellipsis)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return asksBeforeLeaving(
      Scaffold(
        appBar: AppBar(
          title: _title(t),
          automaticallyImplyLeading: !savesWhileTyping,
          actions: [
            if (savesWhileTyping)
              IconButton(
                key: const ValueKey('closePanel'),
                tooltip: t.close,
                icon: const Icon(Icons.close_rounded),
                onPressed: closePanel,
              ),
          ],
        ),
        body: ListenableBuilder(
          listenable: vault,
          builder: (context, _) {
            final group = GroupSettings.of(vault, canonicalGroup(_group.text));
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Form(
                  key: _form,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        vaultField(widget.onVault),
                        _address(t, group),
                        const SizedBox(height: 14),
                        TextFormField(
                          key: const ValueKey('hostName'),
                          controller: _name,
                          decoration: InputDecoration(
                            labelText: t.hostNameLabel,
                            hintText: _host.text.trim().isEmpty ? t.hostNameHint : _host.text.trim(),
                          ),
                        ),
                        if (!_serial) ..._signIn(t, group),
                        const SizedBox(height: 8),
                        _groupAndTags(t),
                        _protocols(t, group),
                        if (_serial)
                          SerialLineFields(settings: _serialLine, onChanged: (v) => change(() => _serialLine = v)),
                        if (!_serial) _route(t, group),
                        _session(t, group),
                        _lookAndNotes(t),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        bottomNavigationBar: editorFooter(saveKey: const ValueKey('saveHost'), missing: _missing(t)),
      ),
    );
  }

  Inherited<int>? _groupPort(GroupSettings group) => switch (_protocol) {
    ConnectionProtocol.ssh => group.port,
    ConnectionProtocol.telnet => group.telnetPort,
    _ => null,
  };

  Widget _address(AppLocalizations t, GroupSettings group) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: TextFormField(
          key: const ValueKey('host'),
          controller: _host,
          focusNode: _addressFocus,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.url,
          autocorrect: false,
          validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
          decoration: _serial
              ? InputDecoration(
                  labelText: t.serialPortLabel,
                  hintText: 'COM3',
                  suffixIcon: SerialPortsButton(onSelected: (v) => _host.text = v),
                )
              : InputDecoration(labelText: t.addressLabel, hintText: t.hostHint, hintTextDirection: TextDirection.ltr),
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
          validator: (_) => _portIsValid
              ? null
              : _serial
              ? t.baudRateInvalid
              : t.portInvalid,
          decoration: InputDecoration(
            labelText: _serial ? t.baudRateLabel : t.portLabel,
            hintText: '${_groupPort(group)?.value ?? defaultPortOf(_protocol)}',
            floatingLabelBehavior: FloatingLabelBehavior.always,
            helperText: switch (_groupPort(group)) {
              final from? when _port.text.trim().isEmpty => t.portFromGroup(from.group),
              _ => null,
            },
          ),
        ),
      ),
    ],
  );

  List<Widget> _signIn(AppLocalizations t, GroupSettings group) {
    final c = context.colors;
    final asTheUser = _ssh && vault is SharedVault && (_ownSignIn ?? group.ownSignIn?.value ?? false);
    final identity = _ssh && !asTheUser ? vault.entry<IdentityEntry>(_identityId) : null;
    return [
      const SizedBox(height: 14),
      if (_ssh && vault is SharedVault) ...[
        InheritedSwitch(
          fieldKey: const ValueKey('ownSignIn'),
          title: t.ownSignIn,
          help: t.ownSignInHelp,
          value: _ownSignIn,
          inherited: group.ownSignIn,
          onChanged: (v) => change(() {
            _ownSignIn = asTheUser ? v : true;
            if (asTheUser) return;
            _password.clear();
            _keyId = null;
            _identityId = null;
          }),
        ),
        const SizedBox(height: 8),
      ],
      if (identity == null) ...[
        UsernameField(
          fieldKey: const ValueKey('username'),
          vault: vault,
          controller: _username,
          offersIdentities: _ssh && !asTheUser,
          onIdentity: (identity) => change(() => _identityId = identity.id),
          decoration: InputDecoration(
            labelText: _telnet ? t.usernameOptional : t.usernameLabel,
            helperText: _username.text.trim().isNotEmpty
                ? null
                : switch (_telnet ? group.telnetUsername : group.username) {
                    null => _telnet ? null : t.usernameAsked,
                    final from => inheritedHint(t, from, from.value),
                  },
          ),
        ),
        if (!asTheUser) ...[
          const SizedBox(height: 14),
          SavedPasswordField(
            name: 'password',
            controller: _password,
            whenEmpty: _telnet
                ? _telnetPasswordHelp(t, group)
                : _keyId != null
                ? t.passwordNotNeededWithKey
                : switch ((group.password, group.keyId)) {
                    (final from?, _) => t.passwordFromGroup(from.identity ?? from.group),
                    (_, final from?) => inheritedHint(
                      t,
                      from,
                      vault.entry<KeyEntry>(from.value)?.name ?? t.deletedEntry,
                    ),
                    _ => t.passwordAskedEachTime,
                  },
          ),
        ],
        if (_ssh && !asTheUser) ...[
          const SizedBox(height: 14),
          _keyField(t, group),
          if (_username.text.trim().isNotEmpty && (_password.text.isNotEmpty || _keyId != null))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('saveAsIdentity'),
                icon: const Icon(Icons.badge_outlined, size: 18),
                label: Text(t.saveAsIdentity),
                onPressed: _saveAsIdentity,
              ),
            ),
        ],
      ],
      if (_ssh && !asTheUser) ...[
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ChoiceField(
                fieldKey: const ValueKey('hostIdentity'),
                label: t.identityLabel,
                value: _identityId,
                options: {for (final x in vault.identities) x.id: x.name},
                emptyLabel: t.noIdentity,
                help: identity == null ? t.identityHelp : identityCredentials(t, vault, identity),
                onChanged: (v) => change(() => _identityId = v),
              ),
            ),
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: IconButton(
                key: const ValueKey('hostNewIdentity'),
                tooltip: t.addIdentity,
                icon: const Icon(Icons.add),
                onPressed: () async {
                  final id = await showIdentityEditor(context, vault);
                  if (id != null && mounted) change(() => _identityId = id);
                },
              ),
            ),
          ],
        ),
      ] else if (_telnet) ...[
        const SizedBox(height: 8),
        Text(t.telnetWarning, style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.4)),
      ],
    ];
  }

  Future<void> _saveAsIdentity() async {
    final id = await showIdentityEditor(
      context,
      vault,
      template: IdentityEntry(
        id: vault.newId(),
        name: '',
        username: _username.text.trim(),
        password: _password.text.isEmpty ? null : _password.text,
        keyId: _keyId,
      ),
    );
    if (id == null || !mounted) return;
    change(() => _identityId = id);
    await offerIdentityToHostsLikeIt(context, vault, id, except: entryId);
  }

  String _telnetPasswordHelp(AppLocalizations t, GroupSettings group) => switch (group.telnetPassword) {
    null => t.telnetPasswordHelp,
    final from => t.passwordFromGroup(from.group),
  };

  Widget _keyField(AppLocalizations t, GroupSettings group) => KeyField(
    fieldKey: const ValueKey('keyChoice'),
    owner: 'host',
    vault: vault,
    value: _keyId,
    emptyLabel: t.noKeyUsePassword,
    inherited: switch (_password.text.isEmpty ? group.keyId : null) {
      null => null,
      final from => t.choiceFromGroup(
        vault.entry<KeyEntry>(from.value)?.name ?? t.deletedEntry,
        from.identity ?? from.group,
      ),
    },
    onChanged: (id) {
      if (mounted) change(() => _keyId = id);
    },
  );

  Widget _groupAndTags(AppLocalizations t) => FormFold(
    key: const ValueKey('part-group'),
    icon: Icons.folder_outlined,
    title: t.partGroupAndTags,
    summary: [if (_group.text.trim().isNotEmpty) canonicalGroup(_group.text), ..._tags].join(' · '),
    open: true,
    children: [
      GroupField(fieldKey: const ValueKey('hostGroup'), vault: vault, controller: _group),
      const SizedBox(height: 14),
      TagsField(known: tagCounts(vault).keys.toList(), tags: _tags, onChanged: (tags) => change(() => _tags = tags)),
    ],
  );

  bool _opensWithMosh(GroupSettings group) =>
      _mosh ?? ((group.mosh?.value ?? false) && isReachedDirectly(vault, draft));

  String _protocolName(AppLocalizations t, GroupSettings group) => switch (_protocol) {
    ConnectionProtocol.telnet => 'Telnet',
    ConnectionProtocol.serial => t.serial,
    _ => ['SSH', if (_opensWithMosh(group)) 'Mosh', if (_alsoTelnet) 'Telnet'].join(', '),
  };

  Widget _protocols(AppLocalizations t, GroupSettings group) {
    final c = context.colors;
    return FormFold(
      key: const ValueKey('part-protocol'),
      controller: _protocolPart,
      icon: Icons.settings_ethernet_rounded,
      title: t.partProtocol,
      summary: _protocolName(t, group),
      open: !_ssh || _alsoTelnet || _mosh == true,
      children: [
        SegmentedButton<ConnectionProtocol>(
          key: const ValueKey('hostProtocol'),
          showSelectedIcon: false,
          segments: [
            const ButtonSegment(value: ConnectionProtocol.ssh, label: Text('SSH')),
            const ButtonSegment(value: ConnectionProtocol.telnet, label: Text('Telnet')),
            if (serialSupported || _serial) ButtonSegment(value: ConnectionProtocol.serial, label: Text(t.serial)),
          ],
          selected: {_protocol},
          onSelectionChanged: (s) => change(() => _choosePort(s.first)),
        ),
        if (_ssh)
          MoshFields(
            value: _mosh,
            inherited: group,
            onChanged: (v) => change(() => _mosh = v),
            command: _moshCommand,
            onCommand: (v) => change(() => _moshCommand = v),
            indirect: !isReachedDirectly(vault, draft),
          ),
        if (_ssh)
          SwitchListTile(
            key: const ValueKey('alsoTelnet'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.alsoTelnet),
            subtitle: Text(t.alsoTelnetHelp, style: TextStyle(color: c.muted)),
            value: _alsoTelnet,
            onChanged: (v) => change(() => _alsoTelnet = v),
          ),
        if (_ssh && _alsoTelnet) ...[
          const SizedBox(height: 8),
          TelnetSignInFields(
            username: _telnetUsername,
            port: _telnetPort,
            password: SavedPasswordField(
              name: 'telnetPassword',
              controller: _telnetPassword,
              whenEmpty: _telnetPasswordHelp(t, group),
            ),
            inherited: group,
            portIsValid: _telnetIsValid,
          ),
          const SizedBox(height: 14),
          Text(t.connectsWith, style: TextStyle(color: c.muted, fontSize: 12.5)),
          const SizedBox(height: 6),
          SegmentedButton<bool>(
            key: const ValueKey('opensWith'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('SSH')),
              ButtonSegment(value: true, label: Text('Telnet')),
            ],
            selected: {_opensWithTelnet},
            onSelectionChanged: (s) => change(() => _opensWithTelnet = s.first),
          ),
          const SizedBox(height: 10),
          Text(t.telnetWarning, style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.4)),
        ],
      ],
    );
  }

  Widget _route(AppLocalizations t, GroupSettings group) {
    String nameOf(String id) => vault.entry<HostEntry>(id)?.name ?? t.deletedEntry;
    final proxyId = _proxyId ?? group.proxyId?.value;
    final hops = _jumpHostIds.isNotEmpty
        ? _jumpHostIds
        : _direct
        ? const <String>[]
        : group.jumpHostIds?.value ?? const <String>[];
    return FormFold(
      key: const ValueKey('part-route'),
      icon: Icons.alt_route_rounded,
      title: t.partRoute,
      summary: [
        if (hops.isEmpty) t.directConnection else t.viaHost(hops.map(nameOf).join(', ')),
        if (hops.isEmpty) ?proxyOrRelayName(t, vault, ChoiceField.idOf(proxyId)),
      ].join(' · '),
      open: _jumpHostIds.isNotEmpty || ChoiceField.idOf(_proxyId) != null,
      children: [
        JumpHostsField(
          fieldKey: const ValueKey('jumpHost'),
          vault: vault,
          candidates: jumpCandidatesFor(vault, entryId),
          hops: _jumpHostIds,
          direct: _direct,
          inherited: group.jumpHostIds,
          help: t.jumpHostHelp,
          onChanged: (hops, {required direct}) => change(() {
            _jumpHostIds = hops;
            _direct = direct;
          }),
        ),
        const SizedBox(height: 14),
        ProxyField(
          vault: vault,
          value: _proxyId,
          inherited: group.proxyId,
          onChanged: (v) => change(() => _proxyId = v),
        ),
      ],
    );
  }

  Widget _session(AppLocalizations t, GroupSettings group) {
    final session = SessionSettings.of(vault, draft);
    String? snippetName(String? id) => vault.entry<SnippetEntry>(id)?.name;
    return FormFold(
      key: const ValueKey('part-session'),
      controller: _sessionPart,
      icon: Icons.terminal_rounded,
      title: _ssh ? t.partSession : t.formSectionTerminal,
      summary: [
        if (_ssh || _telnet) ?snippetName(ChoiceField.idOf(_startupSnippetId ?? group.startupSnippetId?.value)),
        if (session.agentForwarding) t.agentForwarding,
        if (session.allowOldAlgorithms) t.allowOldAlgorithms,
        if (!_serial) session.terminalType,
      ].join(' · '),
      children: [
        TerminalThemeField(
          value: _terminalTheme,
          inherited: group.terminalTheme,
          onChanged: (v) => change(() => _terminalTheme = v),
        ),
        const SizedBox(height: 14),
        TerminalFontFields(
          font: _terminalFont,
          size: _terminalFontSize,
          inheritedFont: group.terminalFont,
          inheritedSize: group.terminalFontSize,
          onFont: (v) => change(() => _terminalFont = v),
          onSize: (v) => change(() => _terminalFontSize = v),
        ),
        const SizedBox(height: 14),
        if (_ssh || _telnet) ...[
          ChoiceField(
            fieldKey: const ValueKey('startupSnippet'),
            label: t.startupSnippetLabel,
            value: _startupSnippetId,
            options: {for (final x in vault.snippets) x.id: x.name},
            emptyLabel: t.noStartupSnippet,
            noneLabel: t.noStartupSnippet,
            inherited: switch (group.startupSnippetId) {
              null => null,
              final from => t.choiceFromGroup(snippetName(from.value) ?? t.deletedEntry, from.group),
            },
            help: _telnet ? t.startupSnippetTelnetHelp : t.startupSnippetHelp,
            onChanged: (v) => change(() => _startupSnippetId = v),
          ),
          const SizedBox(height: 14),
        ],
        if (_ssh) ...[
          TextFormField(
            key: const ValueKey('hostEnv'),
            controller: _env,
            minLines: 2,
            maxLines: 6,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
            validator: (v) => parseEnv(v ?? '') == null ? t.envInvalid : null,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            decoration: InputDecoration(
              labelText: t.envLabel,
              hintText: 'LANG=en_US.UTF-8',
              helperText: group.env.isEmpty ? t.envHelp : t.envFromGroup(formatEnv(group.env).replaceAll('\n', ', ')),
              alignLabelWithHint: true,
            ),
          ),
          InheritedSwitch(
            fieldKey: const ValueKey('agentForwarding'),
            title: t.agentForwarding,
            help: t.agentForwardingHelp,
            value: _agentForwarding,
            inherited: group.agentForwarding,
            onChanged: (v) => change(() => _agentForwarding = v),
          ),
          InheritedSwitch(
            fieldKey: const ValueKey('allowOldAlgorithms'),
            title: t.allowOldAlgorithms,
            help: t.allowOldAlgorithmsHelp,
            value: _allowOldAlgorithms,
            inherited: group.allowOldAlgorithms,
            dangerous: true,
            onChanged: (v) => change(() => _allowOldAlgorithms = v),
          ),
          const SizedBox(height: 8),
        ],
        SessionTextFields(
          vault: vault,
          terminalType: _terminalType,
          charset: _charset,
          backspaceIsCtrlH: _backspaceIsCtrlH,
          inherited: group,
          asksType: !_serial,
          onTerminalType: (v) => change(() => _terminalType = v),
          onCharset: (v) => change(() => _charset = v),
          onBackspace: (v) => change(() => _backspaceIsCtrlH = v),
        ),
      ],
    );
  }

  Widget _lookAndNotes(AppLocalizations t) => FormFold(
    key: const ValueKey('part-look'),
    icon: Icons.palette_outlined,
    title: t.partLookAndNotes,
    summary: _notes.text.trim().split('\n').first,
    children: [
      HostLook(
        os: _os,
        tint: _tint,
        serial: _serial,
        telnet: _telnet,
        ssh: _ssh,
        onOs: (v) => change(() => _os = v),
        onTint: (v) => change(() => _tint = v),
      ),
      const SizedBox(height: 14),
      TextFormField(
        key: const ValueKey('hostNotes'),
        controller: _notes,
        minLines: 2,
        maxLines: 8,
        maxLength: 4000,
        decoration: InputDecoration(labelText: t.notesLabel, hintText: t.notesHint, alignLabelWithHint: true),
      ),
    ],
  );
}
