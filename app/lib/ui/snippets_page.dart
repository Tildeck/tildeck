import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'item_card.dart';
import 'search_box.dart';
import 'snippet_editor.dart';
import 'snippet_folders.dart';
import 'snippet_run.dart';
import 'undo.dart';

export 'snippet_editor.dart' show showSnippetEditor;
export 'snippet_list.dart' show PasteHere, RunHere, RunOnHosts, SnippetChoice, showSnippetPicker;
export 'snippet_run.dart' show snippetCommandToRun;

/// Opens a session on each of [hosts] and runs [snippet] in it.
typedef RunSnippetOn = void Function(SnippetEntry snippet, List<HostEntry> hosts);

/// Saved commands. They live in the vault, so they sync like hosts.
class SnippetsPage extends StatefulWidget {
  const SnippetsPage({super.key, required this.vault, this.onRun});

  final Vault vault;
  final RunSnippetOn? onRun;

  @override
  State<SnippetsPage> createState() => _SnippetsPageState();
}

class _SnippetsPageState extends State<SnippetsPage> {
  Vault get _vault => widget.vault;
  var _query = '';

  /// The snippets chosen to move or delete together; null when not choosing.
  Set<String>? _chosen;

  void _choose([SnippetEntry? first]) => setState(() => _chosen = {?first?.id});

  void _toggle(SnippetEntry snippet) =>
      setState(() => _chosen!.contains(snippet.id) ? _chosen!.remove(snippet.id) : _chosen!.add(snippet.id));

  List<SnippetEntry> get _chosenSnippets => _vault.snippets.where((s) => _chosen!.contains(s.id)).toList();

  Future<void> _move(List<SnippetEntry> snippets) async {
    final folder = await chooseSnippetFolder(context, _vault);
    if (folder == null) return;
    await moveSnippets(_vault, snippets, folder);
    if (mounted) setState(() => _chosen = null);
  }

  Future<void> _delete(List<SnippetEntry> snippets) async {
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    for (final snippet in snippets) {
      await _vault.delete(snippet.id);
    }
    if (mounted) setState(() => _chosen = null);
    show(t.snippetsDeleted(snippets.length), () async {
      for (final snippet in snippets) {
        await _vault.put(snippet);
      }
    });
  }

  Future<void> _run(SnippetEntry snippet) async {
    final hosts = await chooseSnippetHosts(context, _vault, snippet);
    if (hosts != null && mounted) widget.onRun!(snippet, hosts);
  }

  PreferredSizeWidget _bar(AppLocalizations t) {
    final chosen = _chosen;
    if (chosen != null) {
      return AppBar(
        leading: IconButton(
          key: const ValueKey('endChoosing'),
          tooltip: t.cancel,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => setState(() => _chosen = null),
        ),
        title: Text(t.selectedCount(chosen.length)),
        actions: [
          IconButton(
            key: const ValueKey('moveSnippets'),
            tooltip: t.moveToFolder,
            icon: const Icon(Icons.drive_file_move_outlined),
            onPressed: chosen.isEmpty ? null : () => _move(_chosenSnippets),
          ),
          IconButton(
            key: const ValueKey('deleteSnippets'),
            tooltip: t.deleteAction,
            icon: const Icon(Icons.delete_outline),
            onPressed: chosen.isEmpty ? null : () => _delete(_chosenSnippets),
          ),
          const SizedBox(width: 8),
        ],
      );
    }
    return AppBar(
      titleSpacing: !isDesktopLayout(context) && Navigator.canPop(context) ? 0 : null,
      title: Text(t.snippetsTitle),
      actions: [
        FilledButton.icon(
          key: const ValueKey('addSnippet'),
          onPressed: () => showSnippetEditor(context, _vault),
          icon: const Icon(Icons.add),
          label: Text(t.addSnippet),
        ),
        PopupMenuButton<VoidCallback>(
          key: const ValueKey('snippetsMenu'),
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(
              key: const ValueKey('newSnippetFolder'),
              value: () => addSnippetFolder(context, _vault),
              child: Text(t.newFolder),
            ),
            if (_vault.snippets.isNotEmpty)
              PopupMenuItem(key: const ValueKey('chooseSnippets'), value: _choose, child: Text(t.selectSeveral)),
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
          if (folder.isNotEmpty && _chosen == null)
            PopupMenuButton<VoidCallback>(
              key: ValueKey('folderMenu-$folder'),
              iconSize: 18,
              iconColor: c.muted,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: () => showSnippetEditor(context, _vault, folder: folder),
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
    final chosen = _chosen;
    final card = ItemCard(
      tapKey: ValueKey('snippet-${snippet.name}'),
      icon: Icons.code_rounded,
      title: snippet.name,
      subtitle: Text(
        snippet.command,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textDirection: TextDirection.ltr,
        // A command reads left to right, but sits at the start of the row.
        textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
        style: snippetStyle.copyWith(color: c.muted),
      ),
      onTap: chosen == null ? () => showSnippetEditor(context, _vault, snippet: snippet) : () => _toggle(snippet),
      trailing: chosen != null
          ? Checkbox(
              key: ValueKey('choose-${snippet.name}'),
              value: chosen.contains(snippet.id),
              onChanged: (_) => _toggle(snippet),
            )
          : Row(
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
                      value: () => showSnippetEditor(context, _vault, snippet: snippet),
                      child: Text(t.editAction),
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
    return chosen != null ? card : GestureDetector(onLongPress: () => _choose(snippet), child: card);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: _vault,
      builder: (context, _) {
        final all = _vault.snippets;
        final folders = snippetFolderNames(_vault);
        final snippets = all.where((s) => matchesWords(_query, [s.name, s.command, s.folder])).toList();
        final searching = _query.trim().isNotEmpty;
        return Scaffold(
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
              : ListView(
                  padding: listPadding(context),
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
                          when inside.isNotEmpty || folder.isNotEmpty && !searching) ...[
                        if (folders.isNotEmpty) _folderHeader(t, c, folder),
                        if (inside.isEmpty)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(start: 30, bottom: 8),
                            child: Text(t.folderEmpty, style: TextStyle(color: c.muted, fontSize: 13)),
                          )
                        else
                          ItemGrid(children: [for (final snippet in inside) _card(t, c, snippet)]),
                      ],
                  ],
                ),
        );
      },
    );
  }
}
