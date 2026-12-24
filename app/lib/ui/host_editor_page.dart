import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../mosh/start.dart';
import '../ssh/quick_target.dart';
import '../ssh/serial.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/host_os.dart';
import '../theme.dart';
import '../vault/host_folders.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/tags.dart';
import '../vault/vault.dart';
import 'choice_field.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'draft_editing.dart';
import 'form_section.dart';
import 'group_dialogs.dart';
import 'host_look.dart';
import 'identities_page.dart';
import 'keys_page.dart';
import 'mosh_fields.dart';
import 'proxy_editor.dart';
import 'saved_password_field.dart';
import 'tags.dart';
import 'terminal_font_fields.dart';

const terminalTypes = ['xterm-256color', 'xterm', 'vt220', 'vt100', 'linux'];

int defaultPortOf(ConnectionProtocol protocol) => switch (protocol) {
  ConnectionProtocol.ssh || ConnectionProtocol.local => 22,
  ConnectionProtocol.telnet => 23,
  ConnectionProtocol.serial => defaultBaudRate,
};

class _UnfinishedHost {
  const _UnfinishedHost(this.draft, {required this.port, required this.env});

  final HostEntry draft;
  final String port;
  final String env;
}

final _unfinishedHosts = Expando<_UnfinishedHost>();

HostEntry? unfinishedHost(Vault vault) => _unfinishedHosts[vault]?.draft;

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
    _showEditor(context, ({onDone}) => HostEditorPage(vault: vault, host: host, onDone: onDone));

Future<void> showNewHostEditor(BuildContext context, Vault vault, {HostEntry? template}) =>
    _showEditor(context, ({onDone}) => HostEditorPage(vault: vault, template: template, onDone: onDone));

Future<void> _showEditor(BuildContext context, Widget Function({VoidCallback? onDone}) page) {
  if (!isDesktopLayout(context)) {
    return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page()));
  }
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 520, height: 720, child: page(onDone: () => Navigator.pop(context))),
    ),
  );
}

class HostEditorPage extends StatefulWidget {
  const HostEditorPage({super.key, required this.vault, this.host, this.template, this.onDone, this.guard});

  final Vault vault;
  final HostEntry? host;
  final HostEntry? template;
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
  final _moshCommand = TextEditingController();
  String? _keyId;
  String? _identityId;
  String? _startupSnippetId;
  String? _proxyId;
  var _jumpHostIds = const <String>[];
  var _direct = false;
  var _tags = const <String>[];
  var _agentForwarding = false;
  var _allowOldAlgorithms = false;
  String? _terminalType;
  var _charset = TerminalCharset.utf8;
  HostOs? _os;
  HostTint? _tint;
  var _backspaceIsCtrlH = false;
  String? _terminalTheme;
  String? _terminalFont;
  double? _terminalFontSize;
  var _protocol = ConnectionProtocol.ssh;
  var _alsoTelnet = false;
  var _opensWithTelnet = false;
  var _mosh = false;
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
    _moshCommand,
  ];

  bool get _telnet => _protocol == ConnectionProtocol.telnet;
  bool get _serial => _protocol == ConnectionProtocol.serial;
  bool get _ssh => _protocol == ConnectionProtocol.ssh;

  @override
  Vault get vault => widget.vault;

  @override
  late final String entryId = widget.host?.id ?? widget.template?.id ?? _unfinished?.draft.id ?? vault.newId();

  late final _UnfinishedHost? _unfinished = widget.template == null
      ? switch (_unfinishedHosts[vault]) {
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
    final prefilled = unfinished?.draft ?? (startsBlank ? null : template);
    fillFrom(widget.host ?? (startsBlank ? template : null));
    startEditing();
    if (prefilled != null) fillFrom(prefilled);
    if (unfinished != null) {
      _port.text = unfinished.port;
      _env.text = unfinished.env;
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
    _port.text = host.isSsh && host.port == 22 && !host.ownPort ? '' : '${host.port}';
    _username.text = host.username;
    _password.text = host.password ?? '';
    _telnetPort.text = '${host.telnet?.port ?? 23}';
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
    _moshCommand.text = host.moshCommand ?? defaultMoshCommand;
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
      if (pasted.port != null || pasted.telnet) _port.text = '${pasted.portOrUsual}';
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
    return port >= 1 && port <= (_serial ? 4000000 : 65535);
  }

  int? get _validTelnetPort {
    final port = int.tryParse(_telnetPort.text.trim());
    return port == null || port < 1 || port > 65535 ? null : port;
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
              port: _validTelnetPort ?? _notAPort,
              username: _telnetUsername.text.trim(),
              password: _telnetPassword.text.isEmpty ? null : _telnetPassword.text,
            )
          : null,
      opensWithTelnet: ssh && _alsoTelnet && _opensWithTelnet,
      mosh: ssh && _mosh,
      moshCommand: ssh ? moshCommandOf(_moshCommand.text) : null,
      startupSnippetId: ChoiceField.idOf(_startupSnippetId),
      noStartupSnippet: _startupSnippetId == ChoiceField.none,
      tags: _tags,
      env: parseEnv(_env.text) ?? unreadableEnv,
      agentForwarding: _agentForwarding,
      allowOldAlgorithms: ssh && _allowOldAlgorithms,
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

  bool get _telnetIsValid => !_ssh || !_alsoTelnet || _validTelnetPort != null;

  @override
  bool get draftIsValid =>
      _host.text.trim().isNotEmpty && _portIsValid && _telnetIsValid && parseEnv(_env.text) != null;

  @override
  Set<String> get filledInByTheApp => const {'os'};

  @override
  void keepUnfinished(HostEntry draft) =>
      _keepUntilClosed(vault, _UnfinishedHost(draft, port: _port.text, env: _env.text));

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
    if (followsProtocol) _port.text = protocol == ConnectionProtocol.ssh ? '' : '${defaultPortOf(protocol)}';
    _protocol = protocol;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return asksBeforeLeaving(
      Scaffold(
        appBar: AppBar(
          title: Text(widget.host == null ? t.addHost : t.editHost),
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
                        _protocols(t),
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
                  suffixIcon: PopupMenuButton<String>(
                    key: const ValueKey('serialPorts'),
                    icon: const Icon(Icons.usb_rounded),
                    tooltip: t.serialPortsFound,
                    onSelected: (v) => _host.text = v,
                    itemBuilder: (_) {
                      final ports = serialPortNames();
                      return [
                        if (ports.isEmpty) PopupMenuItem(enabled: false, child: Text(t.noSerialPorts)),
                        for (final p in ports) PopupMenuItem(value: p, child: Text(p)),
                      ];
                    },
                  ),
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
            hintText: '${(_ssh ? group.port?.value : null) ?? defaultPortOf(_protocol)}',
            floatingLabelBehavior: FloatingLabelBehavior.always,
            errorMaxLines: 3,
            helperText: _ssh && _port.text.trim().isEmpty && group.port != null
                ? t.portFromGroup(group.port!.group)
                : null,
            helperMaxLines: 3,
          ),
        ),
      ),
    ],
  );

  List<Widget> _signIn(AppLocalizations t, GroupSettings group) {
    final c = context.colors;
    final identity = _ssh ? vault.entry<IdentityEntry>(_identityId) : null;
    final inherits = _ssh ? group : GroupSettings.of(vault, '');
    return [
      const SizedBox(height: 14),
      if (identity == null) ...[
        TextFormField(
          key: const ValueKey('username'),
          controller: _username,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: _telnet ? t.usernameOptional : t.usernameLabel,
            helperText: _username.text.trim().isNotEmpty || _telnet
                ? null
                : switch (inherits.username) {
                    null => t.usernameAsked,
                    final from => inheritedHint(t, from, from.value),
                  },
            helperMaxLines: 3,
          ),
        ),
        const SizedBox(height: 14),
        SavedPasswordField(
          name: 'password',
          controller: _password,
          whenEmpty: _telnet
              ? t.telnetPasswordHelp
              : _keyId != null
              ? t.passwordNotNeededWithKey
              : switch ((inherits.password, inherits.keyId)) {
                  (final from?, _) => t.passwordFromGroup(from.identity ?? from.group),
                  (_, final from?) => inheritedHint(t, from, vault.entry<KeyEntry>(from.value)?.name ?? t.deletedEntry),
                  _ => t.passwordAskedEachTime,
                },
        ),
        if (_ssh) ...[const SizedBox(height: 14), _keyField(t, inherits)],
      ],
      if (_ssh) ...[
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

  Widget _keyField(AppLocalizations t, GroupSettings group) {
    final inherited = _password.text.isEmpty ? group.keyId : null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ChoiceField(
            fieldKey: const ValueKey('keyChoice'),
            label: t.keyLabel,
            value: _keyId,
            options: {for (final k in vault.keys) k.id: k.name},
            emptyLabel: t.noKeyUsePassword,
            inherited: switch (inherited) {
              null => null,
              final from => t.choiceFromGroup(
                vault.entry<KeyEntry>(from.value)?.name ?? t.deletedEntry,
                from.identity ?? from.group,
              ),
            },
            onChanged: (v) => change(() => _keyId = v),
          ),
        ),
        const SizedBox(width: 4),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: PopupMenuButton<Future<String?> Function()>(
            key: const ValueKey('hostAddKey'),
            tooltip: t.addKey,
            icon: const Icon(Icons.add),
            onSelected: (add) async {
              final id = await add();
              if (id != null && mounted) change(() => _keyId = id);
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                key: const ValueKey('hostGenerateKey'),
                value: () => showKeyGenerator(context, vault),
                child: Text(t.generateKey),
              ),
              PopupMenuItem(
                key: const ValueKey('hostImportKey'),
                value: () => showKeyEditor(context, vault),
                child: Text(t.importKey),
              ),
            ],
          ),
        ),
      ],
    );
  }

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

  String _protocolName(AppLocalizations t) => switch (_protocol) {
    ConnectionProtocol.telnet => 'Telnet',
    ConnectionProtocol.serial => t.serial,
    _ => ['SSH', if (_mosh) 'Mosh', if (_alsoTelnet) 'Telnet'].join(', '),
  };

  Widget _protocols(AppLocalizations t) {
    final c = context.colors;
    return FormFold(
      key: const ValueKey('part-protocol'),
      controller: _protocolPart,
      icon: Icons.settings_ethernet_rounded,
      title: t.partProtocol,
      summary: _protocolName(t),
      open: !_ssh || _alsoTelnet || _mosh,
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
            enabled: _mosh,
            onEnabled: (v) => change(() => _mosh = v),
            command: _moshCommand,
            indirect: jumpChainOf(vault, draft).isNotEmpty || ProxyChoice.of(vault, draft).proxy != null,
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
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextFormField(
                  key: const ValueKey('telnetUsername'),
                  controller: _telnetUsername,
                  textDirection: TextDirection.ltr,
                  autocorrect: false,
                  decoration: InputDecoration(labelText: t.usernameLabel),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 96,
                child: TextFormField(
                  key: const ValueKey('telnetPort'),
                  controller: _telnetPort,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.number,
                  validator: (_) => _validTelnetPort == null ? t.portInvalid : null,
                  decoration: InputDecoration(labelText: t.portLabel, errorMaxLines: 3),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SavedPasswordField(name: 'telnetPassword', controller: _telnetPassword, whenEmpty: t.telnetPasswordHelp),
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
        ?vault.entry<ProxyEntry>(ChoiceField.idOf(proxyId))?.name,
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
    final c = context.colors;
    String? snippetName(String? id) => vault.entry<SnippetEntry>(id)?.name;
    final charset = DropdownButtonFormField<TerminalCharset>(
      key: const ValueKey('charset'),
      initialValue: _charset,
      isExpanded: true,
      decoration: InputDecoration(labelText: t.charsetLabel),
      items: [
        for (final charset in TerminalCharset.values)
          DropdownMenuItem(
            value: charset,
            child: Text(_charsetName(t, charset), overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (v) => change(() => _charset = v ?? TerminalCharset.utf8),
    );
    return FormFold(
      key: const ValueKey('part-session'),
      controller: _sessionPart,
      icon: Icons.terminal_rounded,
      title: _ssh ? t.partSession : t.formSectionTerminal,
      summary: [
        if (_ssh) ?snippetName(ChoiceField.idOf(_startupSnippetId ?? group.startupSnippetId?.value)),
        if (_ssh && _agentForwarding) t.agentForwarding,
        if (_ssh && _allowOldAlgorithms) t.allowOldAlgorithms,
        if (!_serial) _terminalType ?? usualTerminalType(vault),
      ].join(' · '),
      children: [
        TerminalThemeField(
          value: _terminalTheme,
          inherited: GroupSettings.of(vault, _group.text).terminalTheme,
          onChanged: (v) => change(() => _terminalTheme = v),
        ),
        const SizedBox(height: 14),
        TerminalFontFields(
          font: _terminalFont,
          size: _terminalFontSize,
          inheritedFont: GroupSettings.of(vault, _group.text).terminalFont,
          inheritedSize: GroupSettings.of(vault, _group.text).terminalFontSize,
          onFont: (v) => change(() => _terminalFont = v),
          onSize: (v) => change(() => _terminalFontSize = v),
        ),
        const SizedBox(height: 14),
        if (_ssh) ...[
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
            help: t.startupSnippetHelp,
            onChanged: (v) => change(() => _startupSnippetId = v),
          ),
          const SizedBox(height: 14),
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
              helperMaxLines: 4,
              errorMaxLines: 3,
              alignLabelWithHint: true,
            ),
          ),
          SwitchListTile(
            key: const ValueKey('agentForwarding'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.agentForwarding),
            subtitle: Text(t.agentForwardingHelp, style: TextStyle(color: c.muted)),
            value: _agentForwarding,
            onChanged: (v) => change(() => _agentForwarding = v),
          ),
          SwitchListTile(
            key: const ValueKey('allowOldAlgorithms'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.allowOldAlgorithms),
            subtitle: Text(t.allowOldAlgorithmsHelp, style: TextStyle(color: _allowOldAlgorithms ? c.danger : c.muted)),
            value: _allowOldAlgorithms,
            onChanged: (v) => change(() => _allowOldAlgorithms = v),
          ),
          const SizedBox(height: 8),
        ],
        if (!_serial) ...[
          DropdownButtonFormField<String?>(
            key: const ValueKey('terminalType'),
            initialValue: _terminalType,
            isExpanded: true,
            decoration: InputDecoration(labelText: t.terminalTypeLabel),
            items: [
              DropdownMenuItem(
                value: null,
                child: Text(t.valueOfSettings(usualTerminalType(vault)), overflow: TextOverflow.ellipsis),
              ),
              for (final type in {...terminalTypes, ?_terminalType}) DropdownMenuItem(value: type, child: Text(type)),
            ],
            onChanged: (v) => change(() => _terminalType = v),
          ),
          const SizedBox(height: 14),
        ],
        charset,
        SwitchListTile(
          key: const ValueKey('backspaceIsCtrlH'),
          contentPadding: EdgeInsets.zero,
          title: Text(t.backspaceIsCtrlH),
          subtitle: Text(t.backspaceIsCtrlHHelp, style: TextStyle(color: c.muted)),
          value: _backspaceIsCtrlH,
          onChanged: (v) => change(() => _backspaceIsCtrlH = v),
        ),
      ],
    );
  }

  static String _charsetName(AppLocalizations t, TerminalCharset charset) {
    final language = switch (charset) {
      TerminalCharset.utf8 => null,
      TerminalCharset.latin1 || TerminalCharset.windows1252 || TerminalCharset.cp850 => t.charsetWestern,
      TerminalCharset.cp437 => 'DOS',
      TerminalCharset.windows1255 || TerminalCharset.iso8859x8 => t.charsetHebrew,
      TerminalCharset.windows1251 => t.charsetCyrillic,
    };
    return language == null ? charset.label : t.charsetFor(charset.label, language);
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
