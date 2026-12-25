import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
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

export 'snippet_editor.dart' show showSnippetEditor;
export 'snippet_list.dart' show PasteHere, RunHere, RunInTerminals, RunOnHosts, SnippetChoice, showSnippetPicker;
export 'snippet_run.dart' show snippetCommandToRun;

typedef RunSnippetOn = void Function(SnippetEntry snippet, List<HostEntry> hosts);

/// Saved commands. They live in the vault, so they sync like hosts.
class SnippetsPage extends StatefulWidget {
  const SnippetsPage({super.key, required this.vault, this.onRun});

  final Vault vault;
  final RunSnippetOn? onRun;

  @override
  State<SnippetsPage> createState() => _SnippetsPageState();
}

class DraggedSnippets {
  const DraggedSnippets(this.snippets);

  final List<SnippetEntry> snippets;
}

class _SnippetsPageState extends State<SnippetsPage> with ItemSelection, EditorPanel {
  Vault get _vault => widget.vault;
  var _query = '';

  final _dragScroll = DragScroll();
  var _dragging = false;
  String? _dropFolder;

  List<SnippetEntry> get _shown => [
    for (final snippet in _vault.snippets)
      if (matchesWords(_query, [snippet.name, snippet.command, snippet.folder])) snippet,
  ];

  @override
  List<String> get shownIds {
    final shown = _shown;
    return [
      for (final folder in [...snippetFolderNames(_vault), ''])
        for (final snippet in shown)
          if (snippet.folder == folder) snippet.id,
    ];
  }

  List<SnippetEntry> get _selectedSnippets => [
    for (final snippet in _vault.snippets)
      if (selected.contains(snippet.id)) snippet,
  ];

  @override
  void initState() {
    super.initState();
    reopenUnfinished<SnippetEntry>(
      _vault,
      (id) =>
          ({onDone, guard}) => SnippetEditorPage(vault: _vault, id: id, onDone: onDone, guard: guard),
    );
  }

  @override
  void dispose() {
    _dragScroll.dispose();
    super.dispose();
  }

  void _edit({SnippetEntry? snippet, String folder = ''}) {
    final (id, editor) = snippetEditor(_vault, snippet: snippet, folder: folder);
    openEditor(id, editor);
  }

  Future<void> _move(List<SnippetEntry> snippets) async {
    final folder = await chooseSnippetFolder(context, _vault);
    if (folder == null) return;
    await moveSnippets(_vault, snippets, folder);
    if (mounted) clearSelection();
  }

  Future<void> _drop(List<SnippetEntry> snippets, String folder) async {
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    clearSelection();
    final takeBack = await moveSnippets(_vault, snippets, folder);
    show(folder.isEmpty ? t.snippetsMovedOut(snippets.length) : t.snippetsMoved(snippets.length, folder), takeBack);
  }

  Future<void> _delete(List<SnippetEntry> snippets) async {
    if (snippets.isEmpty) return;
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    final takeBack = await changeForNow(_vault, deleting: snippets);
    if (mounted) clearSelection();
    show(t.snippetsDeleted(snippets.length), takeBack);
  }

  @override
  void deleteSelected() => _delete(_selectedSnippets);

  Future<void> _run(SnippetEntry snippet) async {
    final hosts = await chooseSnippetHosts(context, _vault, snippet);
    if (hosts != null && mounted) widget.onRun!(snippet, hosts);
  }

  PreferredSizeWidget _bar(AppLocalizations t) {
    if (selecting) {
      return selectionAppBar([
        SelectionAction('moveSnippets', Icons.drive_file_move_outlined, t.moveToFolder, () => _move(_selectedSnippets)),
        SelectionAction('deleteSnippets', Icons.delete_outline_rounded, t.deleteAction, deleteSelected, danger: true),
      ]);
    }
    return AppBar(
      titleSpacing: !isDesktopLayout(context) && (ModalRoute.canPopOf(context) ?? false) ? 0 : null,
      title: Text(t.snippetsTitle),
      actions: [
        HeaderAddButton(key: const ValueKey('addSnippet'), label: t.addSnippet, onPressed: _edit),
        PopupMenuButton<VoidCallback>(
          key: const ValueKey('snippetsMenu'),
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(
              key: const ValueKey('newSnippetFolder'),
              value: () => addSnippetFolder(context, _vault),
              child: Text(t.newFolder),
            ),
          ],
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _folderHeader(AppLocalizations t, TildeckColors c, String folder) => Padding(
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
              key: ValueKey('snippetFolder-$folder'),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: c.muted, fontWeight: FontWeight.w700),
            ),
          ),
          if (folder.isNotEmpty && !selecting)
            PopupMenuButton<VoidCallback>(
              key: ValueKey('folderMenu-$folder'),
              iconSize: 18,
              iconColor: c.muted,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: () => _edit(folder: folder),
                  child: Text(t.addSnippet),
                ),
                PopupMenuItem(
                  key: const ValueKey('renameFolder'),
                  value: () => renameSnippetFolder(context, _vault, folder),
                  child: Text(t.renameFolder),
                ),
                PopupMenuItem(
                  key: const ValueKey('deleteFolder'),
                  value: () => deleteSnippetFolder(context, _vault, folder),
                  child: Text(t.deleteFolder),
                ),
              ],
            ),
        ],
      ),
    ),
  );

  Widget _card(AppLocalizations t, TildeckColors c, SnippetEntry snippet) {
    final card = ItemCard(
      tapKey: ValueKey('snippet-${snippet.name}'),
      icon: Icons.code_rounded,
      title: snippet.name,
      subtitle: Text(
        snippet.command,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textDirection: TextDirection.ltr,
        textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
        style: snippetStyle.copyWith(color: c.muted),
      ),
      selected: selected.contains(snippet.id),
      open: idInPanel == snippet.id,
      onTap: () {
        if (!tapSelects(snippet.id)) _edit(snippet: snippet);
      },
      onLongPress: () => toggleSelected(snippet.id),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.onRun != null)
            IconButton(
              key: ValueKey('runSnippet-${snippet.name}'),
              tooltip: t.runOnHosts,
              color: c.brand,
              icon: const Icon(Icons.play_arrow_rounded),
              onPressed: () => _run(snippet),
            ),
          PopupMenuButton<VoidCallback>(
            key: ValueKey('snippetMenu-${snippet.name}'),
            iconColor: c.muted,
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: () => _edit(snippet: snippet),
                child: Text(t.editAction),
              ),
              PopupMenuItem(
                key: const ValueKey('selectItem'),
                value: () => toggleSelected(snippet.id),
                child: Text(t.selectAction),
              ),
              PopupMenuItem(value: () => _move([snippet]), child: Text(t.moveToFolder)),
              PopupMenuItem(
                key: const ValueKey('deleteSnippet'),
                value: () => _delete([snippet]),
                child: Text(t.deleteAction),
              ),
            ],
          ),
        ],
      ),
    );
    if (!isDesktopLayout(context)) return card;
    final dragged = selected.contains(snippet.id) ? _selectedSnippets : [snippet];
    return MouseDrag(
      data: DraggedSnippets(dragged),
      icon: Icons.code_rounded,
      label: dragged.length == 1 ? snippet.name : t.selectedCount(dragged.length),
      onMove: (position) {
        _dragScroll.follow(position);
        if (!_dragging) setState(() => _dragging = true);
      },
      onEnd: () {
        _dragScroll.stop();
        if (mounted) {
          setState(() {
            _dragging = false;
            _dropFolder = null;
          });
        }
      },
      child: card,
    );
  }

  Widget _dropsInto(String folder, Widget child) => DragTarget<DraggedSnippets>(
    onWillAcceptWithDetails: (drag) {
      if (_dropFolder != folder) setState(() => _dropFolder = folder);
      return drag.data.snippets.any((snippet) => snippet.folder != folder);
    },
    onAcceptWithDetails: (drag) => _drop([
      for (final snippet in drag.data.snippets)
        if (snippet.folder != folder) snippet,
    ], folder),
    builder: (context, _, _) {
      final lit = _dragging && _dropFolder == folder;
      final c = context.colors;
      return Container(
        key: ValueKey('dropFolder-$folder'),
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
      listenable: _vault,
      builder: (context, _) {
        forgetMissing((id) => _vault.entry<SnippetEntry>(id) != null);
        final all = _vault.snippets;
        final folders = snippetFolderNames(_vault);
        final snippets = _shown;
        final searching = _query.trim().isNotEmpty;
        return endsSelectionFirst(
          besideEditor(
            closed: !_vault.isUnlocked,
            Scaffold(
              appBar: _bar(t),
              body: all.isEmpty && folders.isEmpty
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
                          if (searching && snippets.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(32),
                              child: Text(
                                t.noMatches,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: c.muted),
                              ),
                            ),
                          for (final folder in [...folders, ''])
                            if (snippets.where((s) => s.folder == folder).toList() case final inside
                                when inside.isNotEmpty ||
                                    (folder.isNotEmpty || _dragging && folders.isNotEmpty) && !searching)
                              _dropsInto(
                                folder,
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    if (folders.isNotEmpty) _folderHeader(t, c, folder),
                                    if (inside.isEmpty)
                                      Padding(
                                        padding: const EdgeInsetsDirectional.only(start: 30, bottom: 8),
                                        child: Text(t.folderEmpty, style: TextStyle(color: c.muted, fontSize: 13)),
                                      )
                                    else
                                      ItemGrid(children: [for (final snippet in inside) _card(t, c, snippet)]),
                                  ],
                                ),
                              ),
                        ],
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}
