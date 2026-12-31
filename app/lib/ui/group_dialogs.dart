import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/groups.dart';
import '../vault/take_back.dart';
import '../vault/host_folders.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'name_dialog.dart';
import 'suggestions.dart';
import 'undo.dart';

class GroupField extends StatelessWidget {
  const GroupField({super.key, this.fieldKey, required this.vault, required this.controller});

  final Key? fieldKey;
  final Vault vault;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return SuggestionField(
      fieldKey: fieldKey,
      controller: controller,
      suggestionsFor: (typed) {
        final wanted = canonicalGroup(typed).toLowerCase();
        return [
          for (final path in folderOrder(groupPaths(vault)))
            if (path.toLowerCase().contains(wanted) && path.toLowerCase() != wanted) path,
        ];
      },
      onChosen: (_) {},
      decoration: InputDecoration(labelText: t.groupLabel, hintText: t.groupPathHint),
    );
  }
}

Future<String?> showGroupPicker(
  BuildContext context,
  Vault vault, {
  required String title,
  bool Function(String path)? offers,
}) => showDialog<String>(
  context: context,
  builder: (_) => _GroupPicker(vault: vault, title: title, offers: offers ?? (_) => true),
);

class _GroupPicker extends StatefulWidget {
  const _GroupPicker({required this.vault, required this.title, required this.offers});

  final Vault vault;
  final String title;
  final bool Function(String path) offers;

  @override
  State<_GroupPicker> createState() => _GroupPickerState();
}

class _GroupPickerState extends State<_GroupPicker> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final typed = canonicalGroup(_typed.text);
    final paths = folderOrder(groupPaths(widget.vault)).where(widget.offers).toList();
    final shown = [
      for (final path in paths)
        if (path.toLowerCase().contains(typed.toLowerCase())) path,
    ];
    final isNew = typed.isNotEmpty && !groupNameTaken(widget.vault, typed) && widget.offers(typed);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('groupSearch'),
              controller: _typed,
              autofocus: isDesktopLayout(context),
              textAlignVertical: TextAlignVertical.center,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (isNew) {
                  Navigator.pop(context, typed);
                } else if (shown.length == 1) {
                  Navigator.pop(context, shown.single);
                }
              },
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                hintText: t.groupSearchHint,
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (typed.isEmpty)
                    ListTile(
                      key: const ValueKey('pickNoGroup'),
                      dense: true,
                      leading: Icon(Icons.folder_off_outlined, size: 20, color: c.muted),
                      title: Text(t.noGroup),
                      onTap: () => Navigator.pop(context, ''),
                    ),
                  if (isNew)
                    ListTile(
                      key: const ValueKey('pickNewGroup'),
                      dense: true,
                      leading: Icon(Icons.create_new_folder_outlined, size: 20, color: c.brand),
                      title: Text(t.createGroupNamed(typed)),
                      onTap: () => Navigator.pop(context, typed),
                    ),
                  for (final path in shown)
                    ListTile(
                      key: ValueKey('pickGroup-$path'),
                      dense: true,
                      leading: Icon(Icons.folder_outlined, size: 20, color: c.muted),
                      title: Text(path),
                      onTap: () => Navigator.pop(context, path),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel))],
    );
  }
}

String? _problemWithGroupName(AppLocalizations t, Vault vault, String parent, String name, {String? renaming}) {
  if (name.contains('/')) return t.groupNameSlash;
  return groupNameTaken(vault, childPath(parent, name), renaming: renaming) ? t.groupNameTaken : null;
}

Future<String?> createGroupWithDialog(BuildContext context, Vault vault, {String parent = ''}) async {
  final t = AppLocalizations.of(context);
  final name = await showNameDialog(
    context,
    title: parent.isEmpty ? t.newGroup : t.newGroupInside(parent),
    label: t.groupNameLabel,
    problemWith: (name) => _problemWithGroupName(t, vault, parent, name),
  );
  if (name == null) return null;
  final path = childPath(parent, name);
  await createGroup(vault, path);
  return path;
}

Future<String?> renameGroupWithDialog(BuildContext context, Vault vault, String path) async {
  final t = AppLocalizations.of(context);
  final parent = parentOf(path);
  final name = await showNameDialog(
    context,
    title: t.renameGroup,
    label: t.groupNameLabel,
    initial: leafOf(path),
    problemWith: (name) => _problemWithGroupName(t, vault, parent, name, renaming: path),
  );
  if (name == null || name == leafOf(path)) return null;
  final renamed = childPath(parent, name);
  await moveGroup(vault, path, renamed);
  return renamed;
}

bool canMoveGroup(Vault vault, String path, String target) =>
    target != parentOf(path) &&
    target != path &&
    !target.startsWith('$path/') &&
    !groupNameTaken(vault, childPath(target, leafOf(path)), renaming: path);

Future<String?> moveGroupWithDialog(BuildContext context, Vault vault, String path) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final target = await showGroupPicker(
    context,
    vault,
    title: t.moveGroupTitle(leafOf(path)),
    offers: (target) => target != path && !target.startsWith('$path/'),
  );
  if (target == null || target == parentOf(path)) return null;
  if (!canMoveGroup(vault, path, target)) {
    messenger.showSnackBar(SnackBar(content: Text(t.groupNameTakenThere(leafOf(path)))));
    return null;
  }
  final moved = childPath(target, leafOf(path));
  await moveGroup(vault, path, moved);
  return moved;
}

Future<void> dropGroup(BuildContext context, Vault vault, String path, String target) async {
  if (!canMoveGroup(vault, path, target)) return;
  final t = AppLocalizations.of(context);
  final show = undoOf(context);
  final name = leafOf(path);
  final takeBack = await moveGroup(vault, path, childPath(target, name));
  show(target.isEmpty ? t.groupMovedOut(name) : t.groupMoved(name, target), takeBack);
}

enum _GroupHosts { keep, delete }

Future<bool> deleteGroupWithDialog(BuildContext context, Vault vault, String path) async {
  final t = AppLocalizations.of(context);
  final hosts = hostsInGroup(vault, path);
  final parent = parentOf(path);
  final choice = hosts.isEmpty
      ? _GroupHosts.keep
      : await showDialog<_GroupHosts>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(t.deleteGroupTitle(leafOf(path))),
            content: Text(
              parent.isEmpty ? t.deleteGroupBody(hosts.length) : t.deleteGroupBodyInside(hosts.length, parent),
            ),
            actionsOverflowButtonSpacing: 4,
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
              TextButton(
                key: const ValueKey('deleteGroupHosts'),
                style: TextButton.styleFrom(foregroundColor: context.colors.danger),
                onPressed: () => Navigator.pop(context, _GroupHosts.delete),
                child: Text(t.deleteGroupAndHosts(hosts.length)),
              ),
              FilledButton(
                key: const ValueKey('keepGroupHosts'),
                onPressed: () => Navigator.pop(context, _GroupHosts.keep),
                child: Text(t.deleteGroupKeepHosts),
              ),
            ],
          ),
        );
  if (choice == null) return false;
  if (!context.mounted) return false;
  final show = undoOf(context);
  final TakeBack takeBack;
  if (choice == _GroupHosts.delete) {
    takeBack = await deleteGroupWithHosts(vault, path);
  } else {
    takeBack = await deleteGroupKeepingHosts(vault, path);
  }
  show(t.groupDeleted(leafOf(path)), takeBack);
  return true;
}
