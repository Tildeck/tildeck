import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/pane_tree.dart';
import '../theme.dart';
import 'session_tab.dart';

Future<String?> askTabName(BuildContext context, String current) => showDialog<String>(
  context: context,
  builder: (context) {
    final t = AppLocalizations.of(context);
    return _NameDialog(
      title: t.renameTab,
      fieldKey: const ValueKey('tabName'),
      decoration: InputDecoration(labelText: t.tabNameLabel, helperText: t.tabNameHelp),
      initial: current,
      allowEmpty: true,
    );
  },
);

Future<String?> askWorkspaceName(BuildContext context, {required String title, String current = ''}) =>
    showDialog<String>(
      context: context,
      builder: (context) {
        final t = AppLocalizations.of(context);
        return _NameDialog(
          title: title,
          initial: current,
          fieldKey: const ValueKey('workspaceName'),
          saveKey: const ValueKey('saveWorkspaceConfirm'),
          decoration: InputDecoration(labelText: t.workspaceNameLabel, hintText: t.workspaceNameHint),
        );
      },
    );

typedef CloseAnswer = ({bool askAgain});

Future<CloseAnswer?> askToClose(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) => showDialog<CloseAnswer>(
  context: context,
  builder: (_) => _CloseDialog(title: title, body: body, action: action),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.fieldKey,
    required this.decoration,
    this.saveKey,
    this.initial = '',
    this.allowEmpty = false,
  });

  final String title;
  final Key fieldKey;
  final Key? saveKey;
  final InputDecoration decoration;
  final String initial;
  final bool allowEmpty;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty || widget.allowEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: widget.fieldKey,
        controller: _name,
        autofocus: true,
        decoration: widget.decoration,
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: widget.saveKey, onPressed: _save, child: Text(t.save)),
      ],
    );
  }
}

class _CloseDialog extends StatefulWidget {
  const _CloseDialog({required this.title, required this.body, required this.action});

  final String title;
  final String body;
  final String action;

  @override
  State<_CloseDialog> createState() => _CloseDialogState();
}

class _CloseDialogState extends State<_CloseDialog> {
  bool _stopAsking = false;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.body, style: const TextStyle(height: 1.45)),
            const SizedBox(height: 12),
            CheckboxListTile(
              key: const ValueKey('dontAskAgain'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              visualDensity: VisualDensity.compact,
              value: _stopAsking,
              onChanged: (value) => setState(() => _stopAsking = value ?? false),
              title: Text(t.dontAskAgain),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(key: const ValueKey('keepOpen'), onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmClose'),
          autofocus: true,
          style: FilledButton.styleFrom(backgroundColor: c.danger),
          onPressed: () => Navigator.pop(context, (askAgain: !_stopAsking)),
          child: Text(widget.action),
        ),
      ],
    );
  }
}

typedef WorkspaceChoice = ({WorkspaceTab? workspace});

Future<WorkspaceChoice?> askWhichWorkspace(BuildContext context, List<WorkspaceTab> open) =>
    showDialog<WorkspaceChoice>(
      context: context,
      builder: (context) {
        final t = AppLocalizations.of(context);
        final c = context.colors;
        Widget choice(Key key, IconData icon, String title, WorkspaceTab? workspace) {
          final full = (workspace?.panes.length ?? 0) >= PaneNode.most;
          return ListTile(
            key: key,
            enabled: !full,
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: Icon(icon, color: c.brand),
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: workspace?.titleIsAddress ?? false ? TextDirection.ltr : null,
            ),
            onTap: () => Navigator.pop(context, (workspace: workspace)),
          );
        }

        return SimpleDialog(
          title: Text(t.openSideBySide),
          children: [
            SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  choice(const ValueKey('newWorkspace'), Icons.add_rounded, t.newWorkspace, null),
                  for (final (i, workspace) in open.indexed)
                    choice(ValueKey('intoWorkspace-$i'), Icons.dashboard_outlined, workspace.title, workspace),
                ],
              ),
            ),
          ],
        );
      },
    );
