import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'key_editor.dart' show dialogInsets;
import 'undo.dart';

/// Every snippet folder by name: those snippets are in, and empty ones.
List<String> snippetFolderNames(Vault vault) => {
  for (final folder in vault.snippetFolders) folder.name,
  for (final snippet in vault.snippets) snippet.folder,
}.where((name) => name.isNotEmpty).toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

Future<void> moveSnippets(Vault vault, Iterable<SnippetEntry> snippets, String folder) async {
  for (final snippet in snippets.toList()) {
    if (snippet.folder != folder) await vault.put(snippet.copyWith(folder: folder));
  }
}

Future<void> addSnippetFolder(BuildContext context, Vault vault) async {
  final t = AppLocalizations.of(context);
  final name = await _askFolderName(context, title: t.newFolder);
  if (name == null || snippetFolderNames(vault).contains(name)) return;
  await vault.put(SnippetFolderEntry(id: vault.newId(), name: name));
}

Future<void> renameSnippetFolder(BuildContext context, Vault vault, String folder) async {
  final name = await _askFolderName(context, title: AppLocalizations.of(context).renameFolder, initial: folder);
  if (name == null || name == folder) return;
  for (final entry in vault.snippetFolders.where((f) => f.name == folder)) {
    await vault.put(SnippetFolderEntry(id: entry.id, name: name));
  }
  await moveSnippets(vault, vault.snippets.where((s) => s.folder == folder), name);
}

/// Deletes [folder]; its snippets stay, in no folder.
Future<void> deleteSnippetFolder(BuildContext context, Vault vault, String folder) async {
  final show = undoOf(context);
  final message = AppLocalizations.of(context).snippetFolderDeleted(folder);
  final entries = vault.snippetFolders.where((f) => f.name == folder).toList();
  final inside = vault.snippets.where((s) => s.folder == folder).toList();
  for (final entry in entries) {
    await vault.delete(entry.id);
  }
  await moveSnippets(vault, inside, '');
  show(message, () async {
    for (final entry in entries) {
      await vault.put(entry);
    }
    await moveSnippets(vault, [for (final s in inside) ?vault.entry<SnippetEntry>(s.id)], folder);
  });
}

/// Chooses a folder to move snippets to; an empty name is none, null when
/// cancelled.
Future<String?> chooseSnippetFolder(BuildContext context, Vault vault) async {
  final t = AppLocalizations.of(context);
  final chosen = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(t.moveToFolder),
      children: [
        for (final name in snippetFolderNames(vault))
          _FolderOption(key: ValueKey('moveTo-$name'), icon: Icons.folder_outlined, label: name, value: name),
        _FolderOption(key: const ValueKey('moveTo-'), icon: Icons.folder_off_outlined, label: t.noFolder, value: ''),
        _FolderOption(
          key: const ValueKey('moveToNew'),
          icon: Icons.create_new_folder_outlined,
          label: t.newFolder,
          value: '\n',
        ),
      ],
    ),
  );
  if (chosen != '\n' || !context.mounted) return chosen;
  return _askFolderName(context, title: t.newFolder);
}

class _FolderOption extends StatelessWidget {
  const _FolderOption({super.key, required this.icon, required this.label, required this.value});

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 24),
    leading: Icon(icon),
    title: Text(label),
    onTap: () => Navigator.pop(context, value),
  );
}

Future<String?> _askFolderName(BuildContext context, {required String title, String initial = ''}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _FolderNameDialog(title: title, initial: initial),
    );

class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      insetPadding: dialogInsets,
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: TextField(
          key: const ValueKey('folderName'),
          controller: _name,
          autofocus: true,
          decoration: InputDecoration(labelText: t.folderLabel, hintText: t.snippetFolderHint),
          onSubmitted: (_) => _save(),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('saveFolderName'), onPressed: _save, child: Text(t.save)),
      ],
    );
  }
}
