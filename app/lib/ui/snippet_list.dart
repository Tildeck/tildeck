import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'search_box.dart';
import 'snippet_editor.dart';
import 'snippet_run.dart';

/// What to do with a snippet picked from an open session.
sealed class SnippetChoice {
  const SnippetChoice(this.snippet);
  final SnippetEntry snippet;
}

class RunHere extends SnippetChoice {
  const RunHere(super.snippet);
}

/// Put on the line; the user still presses Enter.
class PasteHere extends SnippetChoice {
  const PasteHere(super.snippet);
}

class RunOnHosts extends SnippetChoice {
  const RunOnHosts(super.snippet, this.hosts);
  final List<HostEntry> hosts;
}

/// Picks a snippet for the current session, or runs one on several saved
/// hosts at once, each in a new session.
Future<SnippetChoice?> showSnippetPicker(BuildContext context, Vault vault) => showModalBottomSheet<SnippetChoice>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.72,
        child: SnippetList(
          vault: vault,
          title: AppLocalizations.of(context).snippetsTitle,
          tapRuns: true,
          onChoice: (choice) => Navigator.pop(context, choice),
        ),
      ),
    ),
  ),
);

/// The snippets by folder, to run or paste, with a search and a preview.
class SnippetList extends StatefulWidget {
  const SnippetList({super.key, required this.vault, required this.onChoice, this.title, this.tapRuns = false});

  final Vault vault;
  final ValueChanged<SnippetChoice> onChoice;
  final String? title;

  /// A tap runs, and a long press shows the preview; otherwise a click shows
  /// the preview, and its button runs.
  final bool tapRuns;

  @override
  State<SnippetList> createState() => _SnippetListState();
}

class _SnippetListState extends State<SnippetList> {
  Vault get _vault => widget.vault;
  var _query = '';
  String? _open;
  final _closed = <String>{};

  void _toggle(SnippetEntry snippet) => setState(() => _open = _open == snippet.id ? null : snippet.id);

  Future<void> _onHosts(SnippetEntry snippet) async {
    final hosts = await chooseSnippetHosts(context, _vault, snippet);
    if (hosts != null && mounted) widget.onChoice(RunOnHosts(snippet, hosts));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: _vault,
      builder: (context, _) {
        final all = _vault.snippets;
        final shown = all.where((s) => matchesWords(_query, [s.name, s.command, s.folder])).toList();
        final folders = shown.map((s) => s.folder).toSet().toList()
          ..sort((a, b) => a.isEmpty ? 1 : (b.isEmpty ? -1 : a.toLowerCase().compareTo(b.toLowerCase())));
        final named = folders.any((f) => f.isNotEmpty);
        final searching = _query.trim().isNotEmpty;
        return Column(
          children: [
            if (widget.title case final title?)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
                    _addButton(t),
                  ],
                ),
              ),
            if (all.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: SearchBox(
                        fieldKey: const ValueKey('searchSnippets'),
                        hint: t.searchSnippets,
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    ),
                    if (widget.title == null)
                      IconButton(
                        key: const ValueKey('pickerAddSnippet'),
                        tooltip: t.addSnippet,
                        onPressed: () => showSnippetEditor(context, _vault),
                        icon: const Icon(Icons.add_rounded),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              all.isEmpty ? t.noSnippetsYet : t.noMatches,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: c.muted, height: 1.5),
                            ),
                            if (all.isEmpty && widget.title == null) ...[const SizedBox(height: 12), _addButton(t)],
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 12),
                      children: [
                        for (final folder in folders) ...[
                          if (named) _folderHeader(t, c, folder),
                          if (searching || !_closed.contains(folder))
                            for (final snippet in shown.where((s) => s.folder == folder)) _row(t, c, snippet),
                        ],
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _addButton(AppLocalizations t) => TextButton.icon(
    key: const ValueKey('pickerAddSnippet'),
    onPressed: () => showSnippetEditor(context, _vault),
    icon: const Icon(Icons.add),
    label: Text(t.addSnippet),
  );

  Widget _folderHeader(AppLocalizations t, TildeckColors c, String folder) {
    final closed = _closed.contains(folder);
    return InkWell(
      key: ValueKey('pickerFolder-$folder'),
      onTap: () => setState(() => closed ? _closed.remove(folder) : _closed.add(folder)),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 8),
        child: Row(
          children: [
            Icon(closed ? Icons.folder_outlined : Icons.folder_open_outlined, size: 17, color: c.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                folder.isEmpty ? t.ungrouped : folder,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.muted, fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ),
            Icon(closed ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 18, color: c.muted),
          ],
        ),
      ),
    );
  }

  Widget _row(AppLocalizations t, TildeckColors c, SnippetEntry snippet) {
    final open = _open == snippet.id;
    void run() => widget.onChoice(RunHere(snippet));
    return Material(
      color: open ? c.brand.withValues(alpha: 0.06) : Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            key: ValueKey('run-${snippet.name}'),
            dense: true,
            contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 6),
            title: Text(
              snippet.name,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
            ),
            subtitle: open
                ? null
                : Text(
                    snippet.command.split('\n').first,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                    textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                    style: snippetStyle.copyWith(color: c.muted, fontSize: 12),
                  ),
            onTap: widget.tapRuns ? run : () => _toggle(snippet),
            onLongPress: widget.tapRuns ? () => _toggle(snippet) : null,
            trailing: widget.tapRuns
                ? IconButton(
                    key: ValueKey('preview-${snippet.name}'),
                    tooltip: t.moreActions,
                    icon: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                    onPressed: () => _toggle(snippet),
                  )
                : IconButton(
                    key: ValueKey('runNow-${snippet.name}'),
                    tooltip: t.runSnippet,
                    icon: Icon(Icons.play_arrow_rounded, color: c.brand),
                    onPressed: run,
                  ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    key: const ValueKey('snippetPreview'),
                    constraints: const BoxConstraints(maxHeight: 200),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.page,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.line),
                    ),
                    child: SingleChildScrollView(
                      child: Text(snippet.command, textDirection: TextDirection.ltr, style: snippetStyle),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    children: [
                      for (final (key, label, action) in [
                        ('previewRun', t.runSnippet, run),
                        ('paste', t.paste, () => widget.onChoice(PasteHere(snippet))),
                        ('runOnHosts', t.runOnHosts, () => _onHosts(snippet)),
                        ('edit', t.editAction, () => showSnippetEditor(context, _vault, snippet: snippet)),
                      ])
                        TextButton(
                          key: ValueKey('$key-${snippet.name}'),
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                          onPressed: action,
                          child: Text(label),
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
