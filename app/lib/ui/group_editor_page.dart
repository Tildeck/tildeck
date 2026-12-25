import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/groups.dart';
import '../vault/host_folders.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'choice_field.dart';
import 'draft_editing.dart';
import 'form_section.dart';
import 'identities_page.dart';
import 'proxy_editor.dart';
import 'saved_password_field.dart';
import 'terminal_font_fields.dart';
import 'username_field.dart';

class GroupEditorPage extends StatefulWidget {
  const GroupEditorPage({super.key, required this.vault, required this.name, this.onDone, this.guard});

  final Vault vault;
  final String name;
  final VoidCallback? onDone;
  final EditorGuard? guard;

  @override
  State<GroupEditorPage> createState() => _GroupEditorPageState();
}

class _GroupEditorPageState extends State<GroupEditorPage> with DraftEditing<GroupEditorPage, GroupEntry> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _port = TextEditingController();
  final _env = TextEditingController();
  String? _keyId;
  String? _snippetId;
  String? _proxyId;
  String? _identityId;
  String? _terminalTheme;
  String? _terminalFont;
  double? _terminalFontSize;
  var _jumpHostIds = const <String>[];

  @override
  Vault get vault => widget.vault;

  @override
  late final String entryId = vault.groupNamed(widget.name)?.id ?? vault.newId();

  @override
  String get draftName => widget.name;

  @override
  VoidCallback? get onPanelDone => widget.onDone;

  @override
  EditorGuard? get guard => widget.guard;

  @override
  void initState() {
    super.initState();
    fillFrom(vault.entry<GroupEntry>(entryId));
    startEditing();
    for (final text in [_username, _password, _port, _env]) {
      text.addListener(draftChanged);
    }
  }

  @override
  void dispose() {
    super.dispose();
    for (final text in [_username, _password, _port, _env]) {
      text.dispose();
    }
  }

  @override
  void fillFrom(GroupEntry? entry) {
    _username.text = entry?.username ?? '';
    _password.text = entry?.password ?? '';
    _port.text = entry?.port == null ? '' : '${entry!.port}';
    _env.text = formatEnv(entry?.env ?? const {});
    _keyId = entry?.keyId;
    _snippetId = entry?.startupSnippetId;
    _proxyId = entry?.proxyId;
    _identityId = entry?.identityId;
    _terminalTheme = entry?.terminalTheme;
    _terminalFont = entry?.terminalFont;
    _terminalFontSize = entry?.terminalFontSize;
    _jumpHostIds = entry?.jumpHostIds ?? const [];
  }

  static const _notAPort = -1;

  int? get _typedPort {
    final text = _port.text.trim();
    return text.isEmpty ? null : int.tryParse(text) ?? _notAPort;
  }

  bool get _portIsValid => switch (_typedPort) {
    null => true,
    final port => port >= 1 && port <= 65535,
  };

  @override
  GroupEntry get draft => GroupEntry(
    id: entryId,
    name: canonicalGroup(widget.name),
    username: _username.text.trim().isEmpty ? null : _username.text.trim(),
    password: _password.text.isEmpty ? null : _password.text,
    port: _typedPort,
    keyId: _keyId,
    startupSnippetId: _snippetId,
    env: parseEnv(_env.text) ?? unreadableEnv,
    jumpHostId: _jumpHostIds.lastOrNull,
    earlierJumpHostIds: _jumpHostIds.isEmpty ? const [] : _jumpHostIds.sublist(0, _jumpHostIds.length - 1),
    proxyId: _proxyId,
    identityId: _identityId,
    terminalTheme: _terminalTheme,
    terminalFont: _terminalFont,
    terminalFontSize: _terminalFontSize,
  );

  @override
  bool get draftIsValid => _portIsValid && parseEnv(_env.text) != null;

  @override
  void showInvalidFields() => _form.currentState?.validate();

  void _clear() {
    fillFrom(null);
    saveAndClose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return asksBeforeLeaving(
      Scaffold(
        appBar: AppBar(
          title: Text(
            t.groupSettingsTitle('${String.fromCharCode(0x2068)}${widget.name}${String.fromCharCode(0x2069)}'),
          ),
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
            final above = GroupSettings.of(vault, parentOf(canonicalGroup(widget.name)));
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
                        Text(t.groupSettingsIntro, style: TextStyle(color: c.muted, height: 1.5)),
                        const SizedBox(height: 20),
                        ..._signIn(t, above),
                        ..._connection(t, above),
                        ..._terminal(t, above),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        bottomNavigationBar: editorFooter(
          saveKey: const ValueKey('saveGroup'),
          missing: _portIsValid ? t.envInvalid : t.portMissing,
          leading: [
            if (vault.entry<GroupEntry>(entryId)?.hasSettings ?? false)
              Flexible(
                child: TextButton(
                  key: const ValueKey('clearGroup'),
                  style: TextButton.styleFrom(foregroundColor: c.danger),
                  onPressed: _clear,
                  child: Text(t.clearGroupSettings, overflow: TextOverflow.ellipsis),
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _signIn(AppLocalizations t, GroupSettings above) {
    final identity = vault.entry<IdentityEntry>(_identityId);
    return [
      FormSectionTitle(t.formSectionSignIn, first: true),
      if (identity == null) ...[
        UsernameField(
          fieldKey: const ValueKey('groupUsername'),
          vault: vault,
          controller: _username,
          onIdentity: (identity) => change(() => _identityId = identity.id),
          decoration: InputDecoration(
            labelText: t.usernameLabel,
            helperText: switch (above.username) {
              final from? when _username.text.trim().isEmpty => inheritedHint(t, from, from.value),
              _ => null,
            },
            helperMaxLines: 3,
          ),
        ),
        const SizedBox(height: 14),
        SavedPasswordField(
          name: 'groupPassword',
          controller: _password,
          whenEmpty: switch (above.password) {
            final from? when _keyId == null => t.passwordFromGroup(from.identity ?? from.group),
            _ => t.groupPasswordHelp,
          },
        ),
        const SizedBox(height: 14),
        ChoiceField(
          fieldKey: const ValueKey('groupKey'),
          label: t.keyLabel,
          value: _keyId,
          options: {for (final k in vault.keys) k.id: k.name},
          emptyLabel: t.noneOption,
          inherited: _password.text.isNotEmpty
              ? null
              : switch (above.keyId) {
                  null => null,
                  final from => t.choiceFromGroup(
                    vault.entry<KeyEntry>(from.value)?.name ?? t.deletedEntry,
                    from.identity ?? from.group,
                  ),
                },
          onChanged: (v) => change(() => _keyId = v),
        ),
        const SizedBox(height: 14),
      ],
      ChoiceField(
        fieldKey: const ValueKey('groupIdentity'),
        label: t.identityLabel,
        value: _identityId,
        options: {for (final x in vault.identities) x.id: x.name},
        emptyLabel: t.noIdentity,
        help: identity == null ? t.groupIdentityHelp : identityCredentials(t, vault, identity),
        onChanged: (v) => change(() => _identityId = v),
      ),
    ];
  }

  List<Widget> _connection(AppLocalizations t, GroupSettings above) => [
    FormSectionTitle(t.formSectionConnection),
    TextFormField(
      key: const ValueKey('groupPort'),
      controller: _port,
      textDirection: TextDirection.ltr,
      keyboardType: TextInputType.number,
      validator: (_) => _portIsValid ? null : t.portInvalid,
      decoration: InputDecoration(
        labelText: t.portLabel,
        hintText: '${above.port?.value ?? 22}',
        floatingLabelBehavior: FloatingLabelBehavior.always,
        helperText: t.groupPortHelp,
        helperMaxLines: 3,
      ),
    ),
    const SizedBox(height: 14),
    JumpHostsField(
      fieldKey: const ValueKey('groupJumpHost'),
      vault: vault,
      candidates: jumpCandidatesFor(vault, null),
      hops: _jumpHostIds,
      inherited: above.jumpHostIds,
      canGoDirect: false,
      help: t.groupJumpHostHelp,
      onChanged: (hops, {required direct}) => change(() => _jumpHostIds = hops),
    ),
    const SizedBox(height: 14),
    ProxyField(
      vault: vault,
      value: _proxyId,
      inherited: above.proxyId,
      canRefuse: false,
      onChanged: (v) => change(() => _proxyId = v),
    ),
  ];

  List<Widget> _terminal(AppLocalizations t, GroupSettings above) => [
    FormSectionTitle(t.formSectionTerminal),
    TerminalThemeField(
      value: _terminalTheme,
      inherited: above.terminalTheme,
      onChanged: (v) => change(() => _terminalTheme = v),
    ),
    const SizedBox(height: 14),
    TerminalFontFields(
      font: _terminalFont,
      size: _terminalFontSize,
      inheritedFont: above.terminalFont,
      inheritedSize: above.terminalFontSize,
      onFont: (v) => change(() => _terminalFont = v),
      onSize: (v) => change(() => _terminalFontSize = v),
    ),
    const SizedBox(height: 14),
    ChoiceField(
      fieldKey: const ValueKey('groupSnippet'),
      label: t.startupSnippetLabel,
      value: _snippetId,
      options: {for (final s in vault.snippets) s.id: s.name},
      emptyLabel: t.noneOption,
      inherited: switch (above.startupSnippetId) {
        null => null,
        final from => t.choiceFromGroup(vault.entry<SnippetEntry>(from.value)?.name ?? t.deletedEntry, from.group),
      },
      onChanged: (v) => change(() => _snippetId = v),
    ),
    const SizedBox(height: 14),
    TextFormField(
      key: const ValueKey('groupEnv'),
      controller: _env,
      minLines: 2,
      maxLines: 6,
      textDirection: TextDirection.ltr,
      autocorrect: false,
      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
      validator: (v) => parseEnv(v ?? '') == null ? t.envInvalid : null,
      decoration: InputDecoration(
        labelText: t.envLabel,
        hintText: 'LANG=en_US.UTF-8',
        helperText: t.envHelp,
        helperMaxLines: 3,
        alignLabelWithHint: true,
      ),
    ),
  ];
}
