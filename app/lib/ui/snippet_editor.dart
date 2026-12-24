import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/snippet_variables.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'key_editor.dart' show dialogInsets;
import 'snippet_folders.dart';
import 'snippet_run.dart' show snippetStyle;

/// Adds or edits a snippet, a new one with [command] or [folder] filled in;
/// returns its id.
Future<String?> showSnippetEditor(
  BuildContext context,
  Vault vault, {
  SnippetEntry? snippet,
  String? command,
  String? folder,
}) => showDialog<String>(
  context: context,
  builder: (_) => _SnippetEditor(vault: vault, snippet: snippet, command: command, folder: folder),
);

class _SnippetEditor extends StatefulWidget {
  const _SnippetEditor({required this.vault, this.snippet, this.command, this.folder});

  final Vault vault;
  final SnippetEntry? snippet;
  final String? command;
  final String? folder;

  @override
  State<_SnippetEditor> createState() => _SnippetEditorState();
}

class _SnippetEditorState extends State<_SnippetEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.snippet?.name);
  late final _command = TextEditingController(text: widget.snippet?.command ?? widget.command);
  late String _folder = widget.snippet?.folder ?? widget.folder ?? '';
  final _commandFocus = FocusNode();

  @override
  void dispose() {
    _name.dispose();
    _command.dispose();
    _commandFocus.dispose();
    super.dispose();
  }

  /// Writes a variable at the cursor, its name selected to type over.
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

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final entry = SnippetEntry(
      id: widget.snippet?.id ?? widget.vault.newId(),
      name: _name.text.trim(),
      command: _command.text,
      folder: _folder.trim(),
      targets: widget.snippet?.targets ?? const [],
    );
    await widget.vault.put(entry);
    if (mounted) Navigator.pop(context, entry.id);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return AlertDialog(
      insetPadding: dialogInsets,
      title: Text(widget.snippet == null ? t.addSnippet : t.editSnippet),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 6),
                TextFormField(
                  key: const ValueKey('snippetName'),
                  controller: _name,
                  autofocus: true,
                  validator: required,
                  decoration: InputDecoration(labelText: t.snippetNameLabel, hintText: t.snippetNameHint),
                ),
                const SizedBox(height: 14),
                Autocomplete<String>(
                  initialValue: TextEditingValue(text: _folder),
                  optionsBuilder: (value) {
                    final typed = value.text.trim().toLowerCase();
                    return snippetFolderNames(widget.vault).where((f) => f.toLowerCase().contains(typed));
                  },
                  onSelected: (v) => _folder = v,
                  fieldViewBuilder: (context, controller, focus, onSubmit) => TextFormField(
                    key: const ValueKey('snippetFolder'),
                    controller: controller,
                    focusNode: focus,
                    onChanged: (v) => _folder = v,
                    decoration: InputDecoration(labelText: t.folderLabel, hintText: t.snippetFolderHint),
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  key: const ValueKey('snippetCommand'),
                  controller: _command,
                  focusNode: _commandFocus,
                  minLines: 3,
                  maxLines: 10,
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
                Container(
                  padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 8, 6),
                  decoration: BoxDecoration(
                    color: c.page,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.line),
                  ),
                  child: ValueListenableBuilder(
                    valueListenable: _command,
                    builder: (context, command, _) {
                      final names = variablesIn(command.text);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.snippetVariablesHelp('{{name}}'),
                            style: TextStyle(color: c.muted, fontSize: 13, height: 1.45),
                          ),
                          Wrap(
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (final name in names)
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
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('saveSnippet'), onPressed: _save, child: Text(t.save)),
      ],
    );
  }
}
