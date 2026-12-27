import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../settings/device_settings.dart';
import '../settings/forwards_at_start.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'draft_editing.dart';
import 'editor_panel.dart';
import 'server_picker.dart' show HostField;

Future<PortForwardEntry?> showForwardEditor(
  BuildContext context,
  Vault vault,
  DeviceSettingsStore settings, {
  PortForwardEntry? rule,
}) async {
  final (id, editor) = forwardEditor(vault, settings, rule: rule);
  await showEditor(context, editor);
  return vault.entry<PortForwardEntry>(id);
}

(String, EditorBuilder) forwardEditor(
  Vault vault,
  DeviceSettingsStore settings, {
  PortForwardEntry? rule,
  String? copyName,
  ValueChanged<Vault>? onVault,
}) {
  final copied = rule != null && copyName != null;
  final id = copied ? vault.newId() : rule?.id ?? newEntryId<PortForwardEntry>(vault);
  final template = copied
      ? VaultEntry.fromJson(id, rule.type, {...rule.dataJson(), 'name': copyName, 'auto_start': false})
            as PortForwardEntry
      : null;
  return (
    id,
    ({onDone, guard}) => ForwardEditorPage(
      vault: vault,
      settings: settings,
      id: id,
      template: template,
      startsAsCopy: copied && vault is PersonalVault && settings.value.startsHere(rule),
      onVault: onVault,
      onDone: onDone,
      guard: guard,
    ),
  );
}

class ForwardEditorPage extends StatefulWidget {
  const ForwardEditorPage({
    super.key,
    required this.vault,
    required this.settings,
    required this.id,
    this.template,
    this.startsAsCopy = false,
    this.onVault,
    this.onDone,
    this.guard,
  });

  final Vault vault;
  final DeviceSettingsStore settings;
  final String id;
  final PortForwardEntry? template;
  final bool startsAsCopy;
  final ValueChanged<Vault>? onVault;
  final VoidCallback? onDone;
  final EditorGuard? guard;

  @override
  State<ForwardEditorPage> createState() => _ForwardEditorPageState();
}

class _ForwardEditorPageState extends State<ForwardEditorPage>
    with DraftEditing<ForwardEditorPage, PortForwardEntry>, KeepsUnfinishedInVault {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _bindHost = TextEditingController();
  final _bindPort = TextEditingController();
  final _destHost = TextEditingController();
  final _destPort = TextEditingController();
  final _nameFocus = FocusNode();
  var _kind = ForwardKind.local;
  var _hostId = '';
  var _startsForOlderVersions = false;
  late var _startsHere = savedOnThisDevice || widget.startsAsCopy;

  late final _isNew = vault.entry<PortForwardEntry>(entryId) == null;

  List<TextEditingController> get _texts => [_name, _bindHost, _bindPort, _destHost, _destPort];

  List<HostEntry> get _hosts => [
    for (final host in vault.hosts)
      if (host.isSsh) host,
  ];

  @override
  Vault get vault => widget.vault;

  @override
  String get entryId => widget.id;

  @override
  String get draftName => _name.text.trim();

  @override
  VoidCallback? get onPanelDone => widget.onDone;

  @override
  EditorGuard? get guard => widget.guard;

  @override
  void initState() {
    super.initState();
    if (_isNew) _nameFocus.requestFocus();
    openDraft(widget.template);
    for (final text in _texts) {
      text.addListener(draftChanged);
    }
  }

  @override
  void dispose() {
    super.dispose();
    for (final text in _texts) {
      text.dispose();
    }
    _nameFocus.dispose();
  }

  bool get _mayStartWithTheApp => vault is PersonalVault;

  static String _portText(int? port) => port == null || port == 0 ? '' : '$port';

  @override
  void fillFrom(PortForwardEntry? entry) {
    _name.text = entry?.name ?? '';
    _bindHost.text = entry?.bindHost ?? '127.0.0.1';
    _bindPort.text = _portText(entry?.bindPort);
    _destHost.text = entry == null || entry.kind == ForwardKind.dynamic ? 'localhost' : entry.destHost;
    _destPort.text = _portText(entry?.destPort);
    _kind = entry?.kind ?? ForwardKind.local;
    _hostId = entry?.hostId ?? _hosts.firstOrNull?.id ?? '';
    _startsForOlderVersions = entry?.autoStart ?? false;
  }

  bool get _hasDestination => _kind != ForwardKind.dynamic;

  static int _portIn(TextEditingController text) => int.tryParse(text.text) ?? 0;

  static bool _isPort(int port) => port >= 1 && port <= 65535;

  @override
  PortForwardEntry get draft => PortForwardEntry(
    id: entryId,
    name: draftName,
    hostId: _hostId,
    kind: _kind,
    bindHost: _bindHost.text.trim(),
    bindPort: _portIn(_bindPort),
    destHost: _hasDestination ? _destHost.text.trim() : '',
    destPort: _hasDestination ? _portIn(_destPort) : 0,
    autoStart: _startsForOlderVersions,
  );

  @override
  bool get onThisDevice => _startsHere;

  @override
  set onThisDevice(bool on) => _startsHere = on;

  @override
  bool get savedOnThisDevice => _mayStartWithTheApp && widget.settings.value.startsHere(draft);

  @override
  Future<void> saveForThisDevice() async {
    if (!_mayStartWithTheApp) return;
    await widget.settings.update(widget.settings.value.startingHere(entryId, on: _startsHere, rules: vault.forwards));
  }

  bool get _hostIsThere => _hosts.any((host) => host.id == _hostId);

  bool get _portsAreValid => _isPort(_portIn(_bindPort)) && (!_hasDestination || _isPort(_portIn(_destPort)));

  bool get _addressesAreValid =>
      _bindHost.text.trim().isNotEmpty && (!_hasDestination || _destHost.text.trim().isNotEmpty);

  @override
  bool get draftIsValid => draftName.isNotEmpty && _hostIsThere && _portsAreValid && _addressesAreValid;

  @override
  void showInvalidFields() {
    _form.currentState?.validate();
    if (draftName.isEmpty) _nameFocus.requestFocus();
  }

  String _missing(AppLocalizations t) => draftName.isEmpty
      ? t.nameMissing
      : !_hostIsThere
      ? t.forwardHostNeeded
      : !_portsAreValid
      ? t.portMissing
      : t.addressMissingInRule;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return asksBeforeLeaving(
      EditorScaffold(
        title: _isNew ? t.addForward : t.editForward,
        form: _form,
        onClose: savesWhileTyping ? closePanel : null,
        footer: editorFooter(saveKey: const ValueKey('saveForward'), missing: _missing(t)),
        children: [
          vaultField(widget.onVault),
          TextFormField(
            key: const ValueKey('forwardName'),
            controller: _name,
            focusNode: _nameFocus,
            validator: required,
            decoration: InputDecoration(labelText: t.forwardNameLabel, hintText: t.forwardNameHint),
          ),
          const SizedBox(height: 14),
          HostField(
            key: const ValueKey('forwardHost'),
            vault: vault,
            label: t.forwardHostLabel,
            host: _hosts.where((host) => host.id == _hostId).firstOrNull,
            onChanged: (host) => change(() => _hostId = host.id),
          ),
          const SizedBox(height: 14),
          SegmentedButton<ForwardKind>(
            key: const ValueKey('forwardKind'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: ForwardKind.local, label: Text(t.forwardLocal)),
              ButtonSegment(value: ForwardKind.remote, label: Text(t.forwardRemote)),
              ButtonSegment(value: ForwardKind.dynamic, label: Text(t.forwardDynamic)),
            ],
            selected: {_kind},
            onSelectionChanged: (s) => change(() => _kind = s.first),
          ),
          const SizedBox(height: 6),
          Text(switch (_kind) {
            ForwardKind.local => t.forwardLocalHelp,
            ForwardKind.remote => t.forwardRemoteHelp,
            ForwardKind.dynamic => t.forwardDynamicHelp,
          }, style: TextStyle(color: context.colors.muted, fontSize: 13, height: 1.4)),
          const SizedBox(height: 14),
          _addressAndPort(
            t,
            'Bind',
            _kind == ForwardKind.remote ? t.forwardServerAddress : t.forwardListenAddress,
            _bindHost,
            _bindPort,
          ),
          if (_hasDestination) ...[
            const SizedBox(height: 14),
            _addressAndPort(t, 'Dest', t.forwardDestination, _destHost, _destPort),
          ],
          if (_mayStartWithTheApp) ...[
            const SizedBox(height: 6),
            SwitchListTile(
              key: const ValueKey('forwardAutoStart'),
              contentPadding: EdgeInsets.zero,
              title: Text(t.forwardAutoStart),
              subtitle: Text(t.forwardAutoStartHelp, style: TextStyle(color: context.colors.muted, fontSize: 12.5)),
              value: _startsHere,
              onChanged: (v) => change(() => _startsHere = v),
            ),
          ],
        ],
      ),
    );
  }

  Widget _addressAndPort(
    AppLocalizations t,
    String end,
    String label,
    TextEditingController address,
    TextEditingController port,
  ) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        flex: 3,
        child: TextFormField(
          key: ValueKey('forward${end}Host'),
          controller: address,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.url,
          autocorrect: false,
          validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
          decoration: InputDecoration(labelText: label),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        flex: 2,
        child: TextFormField(
          key: ValueKey('forward${end}Port'),
          controller: port,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          validator: (_) => _isPort(_portIn(port)) ? null : t.portInvalid,
          decoration: InputDecoration(labelText: t.portLabel, errorMaxLines: 3),
        ),
      ),
    ],
  );
}
