import 'package:flutter/material.dart';

import '../files/entry.dart';
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'file_texts.dart';

Future<String?> askForName(
  BuildContext context, {
  required String title,
  required String label,
  required String action,
  String? initial,
  bool isPath = false,
}) async {
  final typed = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(title: title, label: label, action: action, initial: initial, isPath: isPath),
  );
  final name = typed?.trim() ?? '';
  return name.isEmpty ? null : name;
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.label,
    required this.action,
    this.initial,
    required this.isPath,
  });

  final String title;
  final String label;
  final String action;
  final String? initial;
  final bool isPath;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: _selected(widget.initial ?? ''));

  int _selected(String name) {
    final dot = widget.isPath ? 0 : name.lastIndexOf('.');
    return dot > 0 ? dot : name.length;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('folderName'),
        controller: _name,
        autofocus: true,
        textDirection: TextDirection.ltr,
        onSubmitted: (_) => Navigator.pop(context, _name.text),
        decoration: InputDecoration(labelText: widget.label),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('nameDialogOk'),
          onPressed: () => Navigator.pop(context, _name.text),
          child: Text(widget.action),
        ),
      ],
    );
  }
}

const anotherProgram = '';

Future<String?> chooseUsedProgram(BuildContext context, String name, Iterable<String> programs) => showDialog<String>(
  context: context,
  builder: (context) {
    final t = AppLocalizations.of(context);
    return SimpleDialog(
      title: Text(t.openWithTitle(name)),
      children: [
        for (final program in programs)
          ListTile(
            key: ValueKey('usedProgram-$program'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: const Icon(Icons.apps_rounded),
            title: Text(programName(program), textDirection: TextDirection.ltr, textAlign: startOf(context)),
            subtitle: Text(
              program,
              textDirection: TextDirection.ltr,
              textAlign: startOf(context),
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => Navigator.pop(context, program),
          ),
        ListTile(
          key: const ValueKey('anotherProgram'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: const Icon(Icons.folder_open_rounded),
          title: Text(t.anotherProgram),
          onTap: () => Navigator.pop(context, anotherProgram),
        ),
      ],
    );
  },
);

String programName(String path) =>
    path.substring(path.lastIndexOf(RegExp(r'[\\/]')) + 1).replaceFirst(RegExp(r'\.exe$', caseSensitive: false), '');

Future<bool> confirmDelete(BuildContext context, List<RemoteEntry> entries, {required bool local}) async {
  final t = AppLocalizations.of(context);
  final c = context.colors;
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(local ? t.deleteLocalTitle : t.deleteEntryTitle),
      content: Text(switch (entries) {
        [final one] when one.isDirectory && !one.isLink => t.deleteFolderBody(one.name),
        [final one] => t.deleteFileBody(one.name),
        _ => t.deleteSeveralBody(entries.length),
      }),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmDelete'),
          autofocus: true,
          style: FilledButton.styleFrom(backgroundColor: c.danger),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.deleteAction),
        ),
      ],
    ),
  );
  return sure ?? false;
}

Future<bool> confirmDiscard(BuildContext context, String names) async {
  final t = AppLocalizations.of(context);
  final discard = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t.unsavedTitle),
      content: Text(t.unsavedBody(names)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.keepEditing)),
        FilledButton(
          key: const ValueKey('discardChanges'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.discard),
        ),
      ],
    ),
  );
  return discard ?? false;
}

class PermissionsDialog extends StatefulWidget {
  const PermissionsDialog({super.key, required this.entry});

  final RemoteEntry entry;

  @override
  State<PermissionsDialog> createState() => _PermissionsDialogState();
}

class _PermissionsDialogState extends State<PermissionsDialog> {
  late int _mode = widget.entry.permissions ?? (widget.entry.isDirectory ? 0x1ed : 0x1a4);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    Widget bit(int shift) => Checkbox(
      key: ValueKey('permission-$shift'),
      value: _mode & (1 << shift) != 0,
      onChanged: (v) => setState(() => _mode = v! ? _mode | (1 << shift) : _mode & ~(1 << shift)),
    );
    TableRow row(String who, String? name, int base) => TableRow(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(who),
              if (name != null)
                Text(
                  name,
                  textDirection: TextDirection.ltr,
                  textAlign: startOf(context),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.muted, fontSize: 12, fontFamily: 'JetBrainsMono'),
                ),
            ],
          ),
        ),
        bit(base + 2),
        bit(base + 1),
        bit(base),
      ],
    );
    final header = TextStyle(color: c.muted, fontSize: 12);
    return AlertDialog(
      title: Text(t.permissionsTitle),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.entry.name,
              textDirection: TextDirection.ltr,
              textAlign: startOf(context),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Table(
              columnWidths: const {0: FlexColumnWidth(2)},
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                TableRow(
                  children: [
                    const SizedBox.shrink(),
                    Center(child: Text(t.permissionRead, style: header)),
                    Center(child: Text(t.permissionWrite, style: header)),
                    Center(child: Text(t.permissionRun, style: header)),
                  ],
                ),
                row(t.permissionOwner, widget.entry.owner, 6),
                row(t.permissionGroup, widget.entry.group, 3),
                row(t.permissionOthers, null, 0),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${_mode.toRadixString(8).padLeft(3, '0')}  ${permissionString(_mode)}',
              key: const ValueKey('permissionValue'),
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('savePermissions'),
          onPressed: () => Navigator.pop(context, _mode),
          child: Text(t.save),
        ),
      ],
    );
  }
}

class ConflictDialog extends StatefulWidget {
  const ConflictDialog({super.key, required this.conflict, required this.place});

  final Conflict conflict;
  final String place;

  @override
  State<ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<ConflictDialog> {
  var _forRest = false;

  void _answer(ConflictAnswer answer) {
    widget.conflict.answer(answer, forRest: _forRest);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final conflict = widget.conflict;
    final locale = localeOf(context);
    Widget version(String label, RemoteEntry? entry) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          Expanded(
            child: Wrap(
              spacing: 10,
              children: [
                if (entry?.modified case final at?) Text(formatDate(at, locale), style: TextStyle(color: c.muted)),
                if (entry != null && !entry.isDirectory && entry.size != null)
                  Text(
                    formatSize(entry.size!, locale),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(color: c.muted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return AlertDialog(
      key: const ValueKey('conflictDialog'),
      title: Text(conflict.isFolder ? t.conflictFolderTitle : t.conflictFileTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.conflictBody(conflict.name, widget.place)),
            if (conflict.isFolder && conflict.canReplace)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(t.conflictMergeHelp, style: TextStyle(color: c.muted)),
              ),
            version(t.conflictExisting, conflict.existing),
            version(t.conflictIncoming, conflict.incoming),
            const SizedBox(height: 8),
            if (conflict.isOneOfSeveral)
              CheckboxListTile(
                key: const ValueKey('conflictForRest'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _forRest,
                onChanged: (v) => setState(() => _forRest = v!),
                title: Text(t.conflictForRest),
              ),
          ],
        ),
      ),
      actionsOverflowButtonSpacing: 8,
      actions: [
        TextButton(
          key: const ValueKey('conflictSkip'),
          onPressed: () => _answer(ConflictAnswer.skip),
          child: Text(t.conflictSkip),
        ),
        OutlinedButton(
          key: const ValueKey('conflictKeepBoth'),
          onPressed: () => _answer(ConflictAnswer.keepBoth),
          child: Text(t.conflictKeepBoth),
        ),
        if (conflict.canReplace)
          FilledButton(
            key: const ValueKey('conflictReplace'),
            onPressed: () => _answer(ConflictAnswer.replace),
            child: Text(conflict.isFolder ? t.conflictMerge : t.conflictReplace),
          ),
      ],
    );
  }
}
