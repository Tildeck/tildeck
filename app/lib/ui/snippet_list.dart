import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'search_box.dart';
import 'snippet_editor.dart';
import 'snippet_run.dart';
import 'vault_switcher.dart';

sealed class SnippetChoice {
  const SnippetChoice(this.snippet);
  final SnippetEntry snippet;
}

class RunHere extends SnippetChoice {
  const RunHere(super.snippet);
}

class PasteHere extends SnippetChoice {
  const PasteHere(super.snippet);
}

class RunInTerminals extends SnippetChoice {
  const RunInTerminals(super.snippet);
}

class RunOnHosts extends SnippetChoice {
  const RunOnHosts(super.snippet, this.hosts);
  final List<HostPlace> hosts;
}

Future<SnippetChoice?> showSnippetPicker(BuildContext context, PersonalVault vault, {String? sharedVault}) =>
    showModalBottomSheet<SnippetChoice>(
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
              sharedVault: sharedVault,
              title: AppLocalizations.of(context).snippetsTitle,
              tapRuns: true,
              onChoice: (choice) => Navigator.pop(context, choice),
            ),
          ),
        ),
      ),
    );

class SnippetList extends StatefulWidget {
  const SnippetList({
    super.key,
    required this.vault,
    required this.onChoice,
    this.sharedVault,
    this.title,
    this.tapRuns = false,
  });

  final PersonalVault vault;
  final String? sharedVault;
  final ValueChanged<SnippetChoice> onChoice;
  final String? title;

  final bool tapRuns;

  @override
  State<SnippetList> createState() => _SnippetListState();
}

class _SnippetListState extends State<SnippetList> {
  PersonalVault get _vault => widget.vault;
  var _query = '';
  String? _open;
  final _closed = <String>{};

  List<Vault> get _vaults {
    final first = _vault.vaultWith(widget.sharedVault) ?? _vault;
    return [first, ..._vault.allVaults.where((vault) => vault != first)];
  }

  static String _idOf(SnippetPlace place) => place.vault.refTo(place.snippet.id);

  void _toggle(SnippetPlace place) => setState(() => _open = _open == _idOf(place) ? null : _idOf(place));

  Future<void> _onHosts(SnippetPlace place) async {
    final (:vault, :snippet) = place;
    final hosts = await chooseSnippetHosts(context, vault, snippet);
    if (hosts != null && mounted) widget.onChoice(RunOnHosts(snippet, hosts));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: _vault,
      builder: (context, _) {
        final vaults = _vaults;
        final noSnippets = vaults.every((vault) => vault.snippets.isEmpty);
        final lines = [for (final vault in vaults) ..._linesOf(t, c, vault)];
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
            if (!noSnippets)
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
              child: lines.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              noSnippets ? t.noSnippetsYet : t.noMatches,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: c.muted, height: 1.5),
                            ),
                            if (noSnippets && widget.title == null) ...[const SizedBox(height: 12), _addButton(t)],
                          ],
                        ),
                      ),
                    )
                  : ListView(padding: const EdgeInsets.only(bottom: 12), children: lines),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _linesOf(AppLocalizations t, TildeckColors c, Vault vault) {
    final shown = vault.snippets.where((s) => matchesWords(_query, [s.name, s.command, s.folder])).toList();
    final folders = shown.map((s) => s.folder).toSet().toList()
      ..sort((a, b) => a.isEmpty ? 1 : (b.isEmpty ? -1 : a.toLowerCase().compareTo(b.toLowerCase())));
    final named = folders.any((f) => f.isNotEmpty);
    final searching = _query.trim().isNotEmpty;
    return [
      if (shown.isNotEmpty && _vault.sharedVaults.isNotEmpty)
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: VaultHeading(vault)),
      for (final folder in folders) ...[
        if (named) _folderHeader(t, c, vault.refTo(folder), folder),
        if (searching || !_closed.contains(vault.refTo(folder)))
          for (final snippet in shown.where((s) => s.folder == folder)) _row(t, c, (vault: vault, snippet: snippet)),
      ],
    ];
  }

  Widget _addButton(AppLocalizations t) => TextButton.icon(
    key: const ValueKey('pickerAddSnippet'),
    onPressed: () => showSnippetEditor(context, _vault),
    icon: const Icon(Icons.add),
    label: Text(t.addSnippet),
  );

  Widget _folderHeader(AppLocalizations t, TildeckColors c, String id, String folder) {
    final closed = _closed.contains(id);
    return InkWell(
      key: ValueKey('pickerFolder-$id'),
      onTap: () => setState(() => closed ? _closed.remove(id) : _closed.add(id)),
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

  Widget _row(AppLocalizations t, TildeckColors c, SnippetPlace place) {
    final (:vault, :snippet) = place;
    final name = vault.refTo(snippet.name);
    final open = _open == _idOf(place);
    void run() => widget.onChoice(RunHere(snippet));
    return Material(
      color: open ? c.brand.withValues(alpha: 0.06) : Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            key: ValueKey('run-$name'),
            dense: true,
            contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 6),
            title: Text(
              snippet.name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: context.shape.text(14.5)),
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
            onTap: widget.tapRuns ? run : () => _toggle(place),
            onLongPress: widget.tapRuns ? () => _toggle(place) : null,
            trailing: widget.tapRuns
                ? IconButton(
                    key: ValueKey('preview-$name'),
                    tooltip: t.moreActions,
                    icon: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                    onPressed: () => _toggle(place),
                  )
                : IconButton(
                    key: ValueKey('runNow-$name'),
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
                  SnippetPreview(snippet.command, key: const ValueKey('snippetPreview')),
                  const SizedBox(height: 6),
                  Wrap(
                    children: [
                      for (final (key, label, action) in [
                        ('previewRun', t.runSnippet, run),
                        ('paste', t.paste, () => widget.onChoice(PasteHere(snippet))),
                        ('runInTerminals', t.runInTerminals, () => widget.onChoice(RunInTerminals(snippet))),
                        ('runOnHosts', t.runOnHosts, () => _onHosts(place)),
                        if (vault.takesChanges)
                          ('edit', t.editAction, () => showSnippetEditor(context, vault, snippet: snippet)),
                      ])
                        TextButton(
                          key: ValueKey('$key-$name'),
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
