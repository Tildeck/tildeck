import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/snippet_variables.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'draft_editing.dart';
import 'editor_panel.dart';
import 'snippet_folders.dart';
import 'snippet_run.dart' show editSnippetHosts, snippetHosts, snippetStyle;
import 'suggestions.dart';

Future<String?> showSnippetEditor(
  BuildContext context,
  Vault vault, {
  SnippetEntry? snippet,
  String? command,
  String folder = '',
}) async {
  Vault? chosen;
  VoidCallback? close;
  final (id, editor) = snippetEditor(
    vault,
    snippet: snippet,
    command: command,
    folder: folder,
    onVault: (other) {
      chosen = other;
      close?.call();
    },
  );
  await showEditor(context, ({onDone, guard}) {
    close = onDone;
    return editor(onDone: onDone, guard: guard);
  });
  if (chosen case final other? when context.mounted) return showSnippetEditor(context, other);
  return vault.entry<SnippetEntry>(id)?.id;
}

(String, EditorBuilder) snippetEditor(
  Vault vault, {
  SnippetEntry? snippet,
  String? command,
  String folder = '',
  ValueChanged<Vault>? onVault,
}) {
  final prefilled = command != null || folder.isNotEmpty;
  final id = snippet?.id ?? (prefilled ? vault.newId() : newEntryId<SnippetEntry>(vault));
  final template = prefilled ? SnippetEntry(id: id, name: '', command: command ?? '', folder: folder) : null;
  return (
    id,
    ({onDone, guard}) =>
        SnippetEditorPage(vault: vault, id: id, template: template, onVault: onVault, onDone: onDone, guard: guard),
  );
}

class SnippetEditorPage extends StatefulWidget {
  const SnippetEditorPage({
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
  final SnippetEntry? template;
  final ValueChanged<Vault>? onVault;
  final VoidCallback? onDone;
  final EditorGuard? guard;

  @override
  State<SnippetEditorPage> createState() => _SnippetEditorPageState();
}

class _SnippetEditorPageState extends State<SnippetEditorPage>
    with DraftEditing<SnippetEditorPage, SnippetEntry>, KeepsUnfinishedInVault {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _folder = TextEditingController();
  final _command = TextEditingController();
  final _nameFocus = FocusNode();
  final _commandFocus = FocusNode();
  var _targets = const <String>[];

  late final _isNew = vault.entry<SnippetEntry>(entryId) == null;

  List<TextEditingController> get _texts => [_name, _folder, _command];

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
    _commandFocus.dispose();
  }

  @override
  void fillFrom(SnippetEntry? entry) {
    _name.text = entry?.name ?? '';
    _folder.text = entry?.folder ?? '';
    _command.text = entry?.command ?? '';
    _targets = entry?.targets ?? const [];
  }

  @override
  SnippetEntry get draft => SnippetEntry(
    id: entryId,
    name: draftName,
    command: _command.text,
    folder: _folder.text.trim(),
    targets: _targets,
  );

  @override
  bool get draftIsValid => draftName.isNotEmpty && _command.text.trim().isNotEmpty;

  @override
  void showInvalidFields() {
    _form.currentState?.validate();
    (draftName.isEmpty ? _nameFocus : _commandFocus).requestFocus();
  }

  Future<void> _chooseHosts() async {
    final chosen = await editSnippetHosts(context, vault, _targets);
    if (chosen != null && mounted) change(() => _targets = chosen);
  }

  void _addVariable() {
    final text = _command.text;
    final at = _command.selection.isValid ? _command.selection : TextSelection.collapsed(offset: text.length);
    const name = 'name';
    _command.value = TextEditingValue(
      text: text.replaceRange(at.start, at.end, '{{$name}}'),
      selection: TextSelection(baseOffset: at.start + 2, extentOffset: at.start + 2 + name.length),
    );
    _commandFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return asksBeforeLeaving(
      EditorScaffold(
        title: _isNew ? t.addSnippet : t.editSnippet,
        form: _form,
        onClose: savesWhileTyping ? closePanel : null,
        footer: editorFooter(
          saveKey: const ValueKey('saveSnippet'),
          missing: draftName.isEmpty ? t.nameMissing : t.commandMissing,
        ),
        children: [
          vaultField(widget.onVault),
          TextFormField(
            key: const ValueKey('snippetName'),
            controller: _name,
            focusNode: _nameFocus,
            validator: required,
            decoration: InputDecoration(labelText: t.snippetNameLabel, hintText: t.snippetNameHint),
          ),
          const SizedBox(height: 14),
          SuggestionField(
            fieldKey: const ValueKey('snippetFolder'),
            controller: _folder,
            suggestionsFor: (typed) {
              final wanted = typed.trim().toLowerCase();
              return [
                for (final folder in snippetFolderNames(vault))
                  if (folder.toLowerCase().contains(wanted) && folder.toLowerCase() != wanted) folder,
              ];
            },
            onChosen: (_) {},
            decoration: InputDecoration(labelText: t.folderLabel, hintText: t.snippetFolderHint),
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('snippetCommand'),
            controller: _command,
            focusNode: _commandFocus,
            minLines: 4,
            maxLines: 14,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            style: snippetStyle,
            validator: required,
            decoration: InputDecoration(
              labelText: t.snippetCommandLabel,
              hintText: 'sudo systemctl restart nginx',
              helperText: t.snippetCommandHelp,
              helperMaxLines: 2,
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 14),
          _variables(t),
          const SizedBox(height: 14),
          _hosts(t),
        ],
      ),
    );
  }

  Widget _hosts(AppLocalizations t) {
    final hosts = snippetHosts(vault, _targets);
    return InkWell(
      key: const ValueKey('snippetHosts'),
      onTap: _chooseHosts,
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        isEmpty: hosts.isEmpty,
        decoration: InputDecoration(
          labelText: t.hostsTitle,
          helperText: t.snippetHostsHelp,
          helperMaxLines: 2,
          suffixIcon: const Icon(Icons.unfold_more_rounded, size: 20),
        ),
        child: hosts.isEmpty
            ? null
            : Text(hosts.map((h) => h.name).join(', '), maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _variables(AppLocalizations t) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 8, 6),
      decoration: BoxDecoration(
        color: c.raised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.cardLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t.snippetVariablesHelp('{{name}}', '{{!name}}'),
            style: TextStyle(color: c.muted, fontSize: 13, height: 1.45),
          ),
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final name in variablesIn(_command.text))
                Chip(
                  key: ValueKey('asksFor-$name'),
                  visualDensity: VisualDensity.compact,
                  label: Text(name, textDirection: TextDirection.ltr, style: snippetStyle),
                ),
              TextButton.icon(
                key: const ValueKey('addVariable'),
                onPressed: _addVariable,
                icon: const Icon(Icons.data_object_rounded, size: 18),
                label: Text(t.snippetAddVariable),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
