import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'session_dialogs.dart';
import 'undo.dart';

Future<String?> renameWorkspace(BuildContext context, Vault vault, WorkspaceEntry workspace) async {
  final name = await askWorkspaceName(
    context,
    title: AppLocalizations.of(context).renameWorkspace,
    current: workspace.name,
  );
  final latest = vault.entry<WorkspaceEntry>(workspace.id);
  if (name == null || latest == null) return null;
  await vault.put(latest.changedBy({'name': name}));
  return name;
}

class WorkspaceChip extends StatelessWidget {
  const WorkspaceChip({super.key, required this.vault, required this.workspace, required this.onOpen});

  final Vault vault;
  final WorkspaceEntry workspace;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          key: ValueKey('renameWorkspace-${workspace.id}'),
          leadingIcon: const Icon(Icons.edit_outlined, size: 20),
          onPressed: () => renameWorkspace(context, vault, workspace),
          child: Text(t.renameAction),
        ),
        MenuItemButton(
          key: ValueKey('deleteWorkspace-${workspace.id}'),
          leadingIcon: const Icon(Icons.delete_outline_rounded, size: 20),
          onPressed: () => deleteWithUndo(context, vault, workspace, t.workspaceDeleted(workspace.name)),
          child: Text(t.deleteWorkspace),
        ),
      ],
      builder: (context, menu, _) => GestureDetector(
        onSecondaryTap: menu.open,
        onLongPress: menu.open,
        child: InputChip(
          key: ValueKey('workspace-${workspace.id}'),
          avatar: Icon(Icons.dashboard_outlined, size: 18, color: c.brand),
          label: Text(t.workspaceChip(workspace.name, workspace.hostIds.length)),
          onPressed: onOpen,
          deleteIcon: const Icon(Icons.more_vert_rounded, size: 18),
          deleteButtonTooltipMessage: t.moreActions,
          onDeleted: menu.open,
        ),
      ),
    );
  }
}
