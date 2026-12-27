import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'draft_editing.dart';
import 'editor_panel.dart';
import 'key_field.dart';
import 'saved_password_field.dart';

Future<String?> showIdentityEditor(
  BuildContext context,
  Vault vault, {
  IdentityEntry? identity,
  IdentityEntry? template,
}) async {
  final (id, editor) = identityEditor(vault, identity?.id, template);
  await showEditor(context, editor);
  return vault.entry<IdentityEntry>(id)?.id;
}

(String, EditorBuilder) identityEditor(
  Vault vault, [
  String? existing,
  IdentityEntry? template,
  ValueChanged<Vault>? onVault,
]) {
  final id = existing ?? template?.id ?? newEntryId<IdentityEntry>(vault);
  return (
    id,
    ({onDone, guard}) =>
        IdentityEditorPage(vault: vault, id: id, template: template, onVault: onVault, onDone: onDone, guard: guard),
  );
}

class IdentityEditorPage extends StatefulWidget {
  const IdentityEditorPage({
    super.key,
    required this.vault,
    required this.id,
    this.template,
    this.onVault,
    this.onDone,
    this.guard,
  });

  final Vault vault;
  final String id;
  final IdentityEntry? template;
  final ValueChanged<Vault>? onVault;
  final VoidCallback? onDone;
  final EditorGuard? guard;

  @override
  State<IdentityEditorPage> createState() => _IdentityEditorPageState();
}

class _IdentityEditorPageState extends State<IdentityEditorPage>
    with DraftEditing<IdentityEditorPage, IdentityEntry>, KeepsUnfinishedInVault {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _nameFocus = FocusNode();
  final _usernameFocus = FocusNode();
  String? _keyId;

  late final _isNew = vault.entry<IdentityEntry>(entryId) == null;

  List<TextEditingController> get _texts => [_name, _username, _password];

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
    _usernameFocus.dispose();
  }

  @override
  void fillFrom(IdentityEntry? entry) {
    _name.text = entry?.name ?? '';
    _username.text = entry?.username ?? '';
    _password.text = entry?.password ?? '';
    _keyId = entry?.keyId;
  }

  @override
  IdentityEntry get draft => IdentityEntry(
    id: entryId,
    name: draftName,
    username: _username.text.trim(),
    password: _password.text.isEmpty ? null : _password.text,
    keyId: _keyId,
  );

  @override
  bool get draftIsValid => draftName.isNotEmpty && _username.text.trim().isNotEmpty;

  @override
  void showInvalidFields() {
    _form.currentState?.validate();
    (draftName.isEmpty ? _nameFocus : _usernameFocus).requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return asksBeforeLeaving(
      ListenableBuilder(
        listenable: vault,
        builder: (context, _) => EditorScaffold(
          title: _isNew ? t.addIdentity : t.editIdentity,
          form: _form,
          onClose: savesWhileTyping ? closePanel : null,
          footer: editorFooter(
            saveKey: const ValueKey('saveIdentity'),
            missing: draftName.isEmpty ? t.nameMissing : t.usernameMissing,
          ),
          children: [
            vaultField(widget.onVault),
            TextFormField(
              key: const ValueKey('identityName'),
              controller: _name,
              focusNode: _nameFocus,
              validator: required,
              decoration: InputDecoration(labelText: t.identityNameLabel, hintText: t.identityNameHint),
            ),
            const SizedBox(height: 14),
            TextFormField(
              key: const ValueKey('identityUsername'),
              controller: _username,
              focusNode: _usernameFocus,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              validator: required,
              decoration: InputDecoration(labelText: t.usernameLabel),
            ),
            const SizedBox(height: 14),
            SavedPasswordField(
              name: 'identityPassword',
              controller: _password,
              whenEmpty: _keyId == null ? t.passwordAskedEachTime : t.identityPasswordWithKey,
            ),
            const SizedBox(height: 14),
            KeyField(
              fieldKey: const ValueKey('identityKey'),
              owner: 'identity',
              vault: vault,
              value: _keyId,
              emptyLabel: t.noKeyUsePassword,
              onChanged: (v) {
                if (mounted) change(() => _keyId = v);
              },
            ),
          ],
        ),
      ),
    );
  }
}
