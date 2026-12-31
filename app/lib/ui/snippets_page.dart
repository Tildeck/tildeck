import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/shown_vaults.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'action_menu.dart';
import 'copy_to_vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'editor_panel.dart';
import 'item_card.dart';
import 'item_selection.dart';
import 'mouse_drag.dart';
import 'search_box.dart';
import 'snippet_editor.dart';
import 'snippet_folders.dart';
import 'snippet_run.dart';
import 'undo.dart';
import 'vault_switcher.dart';

export 'snippet_editor.dart' show showSnippetEditor;
export 'snippet_list.dart' show PasteHere, RunHere, RunInTerminals, RunOnHosts, SnippetChoice, showSnippetPicker;
export 'snippet_run.dart' show SnippetPlace, snippetCommandToRun;

typedef RunSnippetOn = void Function(SnippetEntry snippet, List<HostPlace> hosts);

class SnippetsPage extends StatefulWidget {
  const SnippetsPage({super.key, required this.vault, this.onRun});

  final PersonalVault vault;
  final RunSnippetOn? onRun;

  @override
  State<SnippetsPage> createState() => _SnippetsPageState();
}

class DraggedSnippets {
  const DraggedSnippets(this.vault, this.snippets);

  final Vault vault;
  final List<SnippetEntry> snippets;
}

class _SnippetsPageState extends State<SnippetsPage> with ItemSelection, EditorPanel {
  PersonalVault get _vault => widget.vault;
  ShownVaults get _shown => ShownVaults.of(_vault);
  var _query = '';

  final _dragScroll = DragScroll();
  Vault? _draggedFrom;
  (Vault, String)? _dropFolder;

  bool get _searching => _query.trim().isNotEmpty;

  List<SnippetPlace> get _snippets => [
    for (final vault in _shown.all)
      for (final snippet in vault.snippets) (vault: vault, snippet: snippet),
  ];

  static String _idOf(SnippetPlace place) => place.vault.refTo(place.snippet.id);

  List<SnippetEntry> _found(Vault vault) => [
    for (final snippet in vault.snippets)
      if (matchesWords(_query, [snippet.name, snippet.command, snippet.folder])) snippet,
  ];

  @override
  List<String> get shownIds => [
    for (final vault in _shown.all)
      if (_found(vault) case final found)
        for (final folder in [...snippetFolderNames(vault), ''])
          for (final snippet in found)
            if (snippet.folder == folder) vault.refTo(snippet.id),
  ];

  List<SnippetPlace> get _selectedSnippets => [
    for (final place in _snippets)
      if (selected.contains(_idOf(place))) place,
  ];

  ({Vault vault, List<SnippetEntry> snippets})? get _changeableSelection {
    final places = _selectedSnippets, vaults = {for (final place in places) place.vault};
    if (vaults.length != 1 || !vaults.single.takesChanges) return null;
    return (vault: vaults.single, snippets: [for (final place in places) place.snippet]);
  }

  @override
  void initState() {
    super.initState();
    reopenUnfinished<SnippetEntry>(
      _vault,
      (vault, id) => openEditor(
        vault.refTo(id),
        ({onDone, guard}) => SnippetEditorPage(vault: vault, id: id, onVault: _add, onDone: onDone, guard: guard),
        vault: vault,
      ),
    );
  }

  @override
  void dispose() {
    _dragScroll.dispose();
    super.dispose();
  }

  void _add(Vault vault, {String folder = ''}) {
    final (id, editor) = snippetEditor(vault, folder: folder, onVault: _add);
    openEditor(vault.refTo(id), editor, vault: vault);
  }

  void _edit(SnippetPlace place) {
    final (id, editor) = snippetEditor(place.vault, snippet: place.snippet);
    openEditor(place.vault.refTo(id), editor, vault: place.vault);
  }

  void _open(SnippetPlace place) => place.vault.takesChanges
      ? _edit(place)
      : showSnippet(context, place.snippet, onRun: widget.onRun == null ? null : () => _run(place));

  Future<void> _move(Vault vault, List<SnippetEntry> snippets) async {
    final folder = await chooseSnippetFolder(context, vault);
    if (folder == null) return;
    await moveSnippets(vault, snippets, folder);
    if (mounted) clearSelection();
  }

  Future<void> _drop(Vault vault, List<SnippetEntry> snippets, String folder) async {
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    clearSelection();
    final takeBack = await moveSnippets(vault, snippets, folder);
    show(folder.isEmpty ? t.snippetsMovedOut(snippets.length) : t.snippetsMoved(snippets.length, folder), takeBack);
  }

  Future<void> _delete(List<SnippetPlace> places) async {
    if (places.isEmpty || places.any((place) => !place.vault.takesChanges)) return;
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    final takeBack = await deleteFromVaults([for (final (:vault, :snippet) in places) (vault: vault, entry: snippet)]);
    if (mounted) clearSelection();
    show(t.snippetsDeleted(places.length), takeBack);
  }

  @override
  void deleteSelected() => _delete(_selectedSnippets);

  Future<void> _run(SnippetPlace place) async {
    final (:vault, :snippet) = place;
    final hosts = await chooseSnippetHosts(context, vault, snippet);
    if (hosts != null && mounted) widget.onRun!(snippet, hosts);
  }

  PreferredSizeWidget _bar(AppLocalizations t) {
    if (selecting) {
      return selectionAppBar([
        if (_changeableSelection case (:final vault, :final snippets)?) ...[
          SelectionAction('moveSnippets', Icons.drive_file_move_outlined, t.moveToFolder, () => _move(vault, snippets)),
          if (mayCopyFrom(vault))
            SelectionAction(
              'snippetCopyToVault',
              Icons.content_copy_rounded,
              t.copyToVault,
              () => copyToVaultWithDialog(context, vault, snippets),
            ),
        ],
        if (_selectedSnippets.every((place) => place.vault.takesChanges))
          SelectionAction('deleteSnippets', Icons.delete_outline_rounded, t.deleteAction, deleteSelected, danger: true),
      ]);
    }
    final forNew = _shown.forNewEntries;
    return AppBar(
      titleSpacing: !isDesktopLayout(context) && (ModalRoute.canPopOf(context) ?? false) ? 0 : null,
      title: Text(t.snippetsTitle),
      actions: [
        HeaderAddButton(
          key: const ValueKey('addSnippet'),
          label: t.addSnippet,
          onPressed: forNew == null ? null : () => _add(forNew),
        ),
        if (forNew != null)
          ActionMenuButton<VoidCallback>(
            key: const ValueKey('snippetsMenu'),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                key: const ValueKey('newSnippetFolder'),
                value: () => addSnippetFolder(context, forNew),
                child: MenuLabel(Icons.create_new_folder_outlined, t.newFolder),
              ),
            ],
          ),
        SizedBox(width: forNew == null ? 12 : 4),
      ],
    );
  }

  Widget _folderHeader(AppLocalizations t, TildeckColors c, Vault vault, String folder) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 0, 4),
    child: SizedBox(
      height: 40,
      child: Row(
        children: [
          Icon(Icons.folder_outlined, size: 18, color: c.muted),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              folder.isEmpty ? t.ungrouped : folder,
              key: ValueKey('snippetFolder-${vault.refTo(folder)}'),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: c.muted, fontWeight: FontWeight.w700),
            ),
          ),
          if (folder.isNotEmpty && !selecting && vault.takesChanges)
            ActionMenuButton<VoidCallback>(
              key: ValueKey('folderMenu-${vault.refTo(folder)}'),
              iconSize: 18,
              iconColor: c.muted,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  key: const ValueKey('addToFolder'),
                  value: () => _add(vault, folder: folder),
                  child: MenuLabel(Icons.add_rounded, t.addSnippet),
                ),
                PopupMenuItem(
                  key: const ValueKey('renameFolder'),
                  value: () => renameSnippetFolder(context, vault, folder),
                  child: MenuLabel(Icons.drive_file_rename_outline_rounded, t.renameFolder),
                ),
                PopupMenuItem(
                  key: const ValueKey('deleteFolder'),
                  value: () => deleteSnippetFolder(context, vault, folder),
                  child: MenuLabel.delete(t.deleteFolder),
                ),
              ],
            ),
        ],
      ),
    ),
  );

  Widget _card(AppLocalizations t, TildeckColors c, SnippetPlace place) {
    final (:vault, :snippet) = place;
    final id = _idOf(place), name = vault.refTo(snippet.name);
    final command = Text(
      snippet.command,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textDirection: TextDirection.ltr,
      textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
      style: snippetStyle.copyWith(color: c.muted),
    );
    final card = ItemCard(
      tapKey: ValueKey('snippet-$name'),
      icon: Icons.code_rounded,
      title: snippet.name,
      subtitle: switch (VaultBadge.of(vault)) {
        null => command,
        final badge => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            command,
            const SizedBox(height: 6),
            Align(alignment: AlignmentDirectional.centerStart, child: badge),
          ],
        ),
      },
      selected: selected.contains(id),
      open: idInPanel == id,
      onTap: () {
        if (!tapSelects(id)) _open(place);
      },
      onLongPress: () => toggleSelected(id),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.onRun != null)
            IconButton(
              key: ValueKey('runSnippet-$name'),
              tooltip: t.runOnHosts,
              color: c.brand,
              icon: const Icon(Icons.play_arrow_rounded),
              onPressed: () => _run(place),
            ),
          ActionMenuButton<VoidCallback>(
            key: ValueKey('snippetMenu-$name'),
            iconColor: c.muted,
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              if (vault.takesChanges)
                PopupMenuItem(
                  key: const ValueKey('editSnippet'),
                  value: () => _edit(place),
                  child: MenuLabel(Icons.edit_outlined, t.editAction),
                )
              else
                PopupMenuItem(
                  key: const ValueKey('copySnippet'),
                  value: () => copySnippet(context, snippet),
                  child: MenuLabel(Icons.copy_rounded, t.copy),
                ),
              PopupMenuItem(
                key: const ValueKey('selectItem'),
                value: () => toggleSelected(id),
                child: MenuLabel(Icons.check_circle_outline_rounded, t.selectAction),
              ),
              if (vault.takesChanges) ...[
                PopupMenuItem(
                  key: const ValueKey('moveSnippet'),
                  value: () => _move(vault, [snippet]),
                  child: MenuLabel(Icons.drive_file_move_outlined, t.moveToFolder),
                ),
                if (mayCopyFrom(vault))
                  PopupMenuItem(
                    key: const ValueKey('snippetCopyToVault'),
                    value: () => copyToVaultWithDialog(context, vault, [snippet]),
                    child: MenuLabel(Icons.content_copy_rounded, t.copyToVault),
                  ),
                PopupMenuItem(
                  key: const ValueKey('deleteSnippet'),
                  value: () => _delete([place]),
                  child: MenuLabel.delete(t.deleteAction),
                ),
              ],
            ],
          ),
        ],
      ),
    );
    if (!isDesktopLayout(context) || !vault.takesChanges) return card;
    final dragged = !selected.contains(id)
        ? [snippet]
        : switch (_changeableSelection) {
            (vault: final from, :final snippets) when from == vault => snippets,
            _ => [snippet],
          };
    return MouseDrag(
      data: DraggedSnippets(vault, dragged),
      icon: Icons.code_rounded,
      label: dragged.length == 1 ? snippet.name : t.selectedCount(dragged.length),
      onMove: (position) {
        _dragScroll.follow(position);
        if (_draggedFrom != vault) setState(() => _draggedFrom = vault);
      },
      onEnd: () {
        _dragScroll.stop();
        if (mounted) {
          setState(() {
            _draggedFrom = null;
            _dropFolder = null;
          });
        }
      },
      child: card,
    );
  }

  Widget _dropsInto(Vault vault, String folder, Widget child) => DragTarget<DraggedSnippets>(
    onWillAcceptWithDetails: (drag) {
      final lit = drag.data.vault == vault ? (vault, folder) : null;
      if (_dropFolder != lit) setState(() => _dropFolder = lit);
      return lit != null && drag.data.snippets.any((snippet) => snippet.folder != folder);
    },
    onAcceptWithDetails: (drag) => _drop(vault, [
      for (final snippet in drag.data.snippets)
        if (snippet.folder != folder) snippet,
    ], folder),
    builder: (context, _, _) {
      final lit = _draggedFrom != null && _dropFolder == (vault, folder);
      final c = context.colors;
      return Container(
        key: ValueKey('dropFolder-${vault.refTo(folder)}'),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: lit ? c.brand.withValues(alpha: 0.1) : null,
          border: Border.all(color: lit ? c.brand : Colors.transparent),
        ),
        child: child,
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: Listenable.merge([_vault, _shown]),
      builder: (context, _) {
        forgetMissing({for (final place in _snippets) _idOf(place)}.contains);
        final vaults = [
          for (final vault in _shown.all)
            if (vault.snippets.isNotEmpty || snippetFolderNames(vault).isNotEmpty) vault,
        ];
        return endsSelectionFirst(
          besideEditor(
            closed: !_vault.isUnlocked,
            Scaffold(
              appBar: _bar(t),
              body: withVaultSwitcher(
                _vault,
                vaults.isEmpty && !_searching
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            t.noSnippetsYet,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: c.muted, height: 1.5),
                          ),
                        ),
                      )
                    : SingleChildScrollView(
                        key: _dragScroll.listKey,
                        controller: _dragScroll.controller,
                        padding: listPadding(context),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: isDesktopLayout(context) ? 340 : double.infinity),
                                child: SearchBox(
                                  fieldKey: const ValueKey('searchSnippets'),
                                  hint: t.searchSnippets,
                                  onChanged: (v) => setState(() => _query = v),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            if (_searching && vaults.every((vault) => _found(vault).isEmpty))
                              Padding(
                                padding: const EdgeInsets.all(32),
                                child: Text(
                                  t.noMatches,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: c.muted),
                                ),
                              ),
                            for (final vault in vaults) ..._section(t, c, vault),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _section(AppLocalizations t, TildeckColors c, Vault vault) {
    final found = _found(vault), folders = snippetFolderNames(vault);
    return [
      if (_shown.all.length > 1 && (found.isNotEmpty || !_searching)) VaultHeading(vault),
      for (final folder in [...folders, ''])
        if (found.where((s) => s.folder == folder).toList() case final inside
            when inside.isNotEmpty || (folder.isNotEmpty || _draggedFrom == vault && folders.isNotEmpty) && !_searching)
          _dropsInto(
            vault,
            folder,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (folders.isNotEmpty) _folderHeader(t, c, vault, folder),
                if (inside.isEmpty)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 30, bottom: 8),
                    child: Text(t.folderEmpty, style: TextStyle(color: c.muted, fontSize: 13)),
                  )
                else
                  ItemGrid(children: [for (final snippet in inside) _card(t, c, (vault: vault, snippet: snippet))]),
              ],
            ),
          ),
    ];
  }
}
