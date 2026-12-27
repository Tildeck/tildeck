import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../ssh/snippet_variables.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'search_box.dart';

typedef SnippetPlace = ({Vault vault, SnippetEntry snippet});

const snippetStyle = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.4);

final _lastValues = <String, Map<String, String>>{};

Future<String?> snippetCommandToRun(BuildContext context, SnippetEntry snippet, {String? action}) async {
  final names = variablesIn(snippet.command);
  if (names.isEmpty) return fillVariables(snippet.command, const {});
  final values = await showDialog<Map<String, String>>(
    context: context,
    builder: (_) => _VariablesDialog(
      snippet: snippet,
      names: names,
      initial: _lastValues[snippet.id] ?? const {},
      action: action ?? AppLocalizations.of(context).runSnippet,
    ),
  );
  if (values == null) return null;
  _lastValues[snippet.id] = values;
  return fillVariables(snippet.command, values);
}

class _VariablesDialog extends StatefulWidget {
  const _VariablesDialog({required this.snippet, required this.names, required this.initial, required this.action});

  final SnippetEntry snippet;
  final List<String> names;
  final Map<String, String> initial;
  final String action;

  @override
  State<_VariablesDialog> createState() => _VariablesDialogState();
}

class _VariablesDialogState extends State<_VariablesDialog> {
  late final _fields = {for (final n in widget.names) n: TextEditingController(text: widget.initial[n])};

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _run() => Navigator.pop(context, {for (final MapEntry(:key, :value) in _fields.entries) key: value.text});

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(widget.snippet.name),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.snippet.command,
                textDirection: TextDirection.ltr,
                style: snippetStyle.copyWith(color: c.muted),
              ),
              for (final (i, name) in widget.names.indexed) ...[
                const SizedBox(height: 12),
                TextField(
                  key: ValueKey('variable-$name'),
                  controller: _fields[name],
                  autofocus: i == 0,
                  autocorrect: false,
                  textDirection: TextDirection.ltr,
                  style: snippetStyle,
                  textInputAction: i == widget.names.length - 1 ? TextInputAction.done : TextInputAction.next,
                  onSubmitted: (_) => i == widget.names.length - 1 ? _run() : null,
                  decoration: InputDecoration(labelText: name),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('runWithVariables'), onPressed: _run, child: Text(widget.action)),
      ],
    );
  }
}

class SnippetPreview extends StatelessWidget {
  const SnippetPreview(this.command, {super.key, this.maxHeight = 200});

  final String command;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.well,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: SingleChildScrollView(
        child: Text(command, textDirection: TextDirection.ltr, style: snippetStyle),
      ),
    );
  }
}

Future<void> copySnippet(BuildContext context, SnippetEntry snippet) async {
  final messenger = ScaffoldMessenger.of(context);
  final copied = AppLocalizations.of(context).copied;
  await Clipboard.setData(ClipboardData(text: snippet.command));
  messenger.showSnackBar(SnackBar(content: Text(copied)));
}

Future<void> showSnippet(BuildContext context, SnippetEntry snippet, {VoidCallback? onRun}) => showDialog<void>(
  context: context,
  builder: (dialog) {
    final t = AppLocalizations.of(dialog);
    void choose(VoidCallback run) {
      Navigator.pop(dialog);
      run();
    }

    return AlertDialog(
      title: Text(snippet.name),
      content: SizedBox(width: 460, child: SnippetPreview(snippet.command, maxHeight: 360)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: Text(t.close)),
        TextButton(
          key: const ValueKey('copyShownSnippet'),
          onPressed: () => choose(() => copySnippet(context, snippet)),
          child: Text(t.copy),
        ),
        if (onRun != null)
          FilledButton(
            key: const ValueKey('runShownSnippet'),
            onPressed: () => choose(onRun),
            child: Text(t.runOnHosts),
          ),
      ],
    );
  },
);

List<HostEntry> _runnable(Vault vault) => vault.hosts.where((h) => h.isSsh).toList();

String _noHosts(AppLocalizations t, Vault vault) => vault is SharedVault ? t.sharedSnippetNoHosts : t.noHostsYet;

List<HostEntry> snippetHosts(Vault vault, List<String> targets) =>
    _runnable(vault).where((h) => targets.contains(h.id)).toList();

Future<List<String>?> editSnippetHosts(BuildContext context, Vault vault, List<String> targets) async {
  final hosts = await showDialog<List<HostEntry>>(
    context: context,
    builder: (context) {
      final t = AppLocalizations.of(context);
      return _HostChooser(
        hosts: _runnable(vault),
        targets: targets,
        empty: _noHosts(t, vault),
        title: t.snippetHostsTitle,
        action: (_) => t.done,
        canBeNone: true,
      );
    },
  );
  return hosts == null ? null : [for (final h in hosts) h.id];
}

Future<List<HostPlace>?> chooseSnippetHosts(BuildContext context, Vault vault, SnippetEntry snippet) async {
  final hosts = await showDialog<List<HostEntry>>(
    context: context,
    builder: (context) {
      final t = AppLocalizations.of(context);
      return _HostChooser(
        hosts: _runnable(vault),
        targets: snippet.targets,
        empty: _noHosts(t, vault),
        title: t.runOnHostsTitle(snippet.name),
        action: t.runOnHostsButton,
      );
    },
  );
  if (hosts == null) return null;
  final latest = vault.entry<SnippetEntry>(snippet.id);
  if (latest != null && vault is PersonalVault) {
    await vault.put(latest.copyWith(targets: [for (final h in hosts) h.id]));
  }
  return hosts.map(vault.at).toList();
}

class _HostChooser extends StatefulWidget {
  const _HostChooser({
    required this.hosts,
    required this.targets,
    required this.empty,
    required this.title,
    required this.action,
    this.canBeNone = false,
  });

  final List<HostEntry> hosts;
  final List<String> targets;
  final String empty;
  final String title;
  final String Function(int count) action;
  final bool canBeNone;

  @override
  State<_HostChooser> createState() => _HostChooserState();
}

class _HostChooserState extends State<_HostChooser> {
  late final _chosen = widget.targets.toSet().intersection({for (final h in widget.hosts) h.id});
  var _query = '';

  Widget _group(String title, List<HostEntry> hosts, {required Key key, bool heading = true}) {
    final count = hosts.where((h) => _chosen.contains(h.id)).length;
    final all = count == hosts.length;
    return CheckboxListTile(
      key: key,
      dense: heading,
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
      tristate: true,
      value: all ? true : (count == 0 ? false : null),
      onChanged: (_) => setState(() {
        final ids = hosts.map((h) => h.id);
        all ? _chosen.removeAll(ids) : _chosen.addAll(ids);
      }),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: heading ? 13 : 14.5,
          color: heading ? context.colors.muted : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final shown = widget.hosts.where((h) => matchesWords(_query, [h.name, h.label, h.group, ...h.tags])).toList();
    final groups = shown.map((h) => h.group).toSet().toList()
      ..sort((a, b) => a.isEmpty ? 1 : (b.isEmpty ? -1 : a.toLowerCase().compareTo(b.toLowerCase())));
    final named = groups.length > 1 || groups.any((g) => g.isNotEmpty);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: widget.hosts.isEmpty
            ? Text(widget.empty)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SearchBox(
                    fieldKey: const ValueKey('searchTargets'),
                    hint: t.searchServers,
                    onChanged: (v) => setState(() => _query = v),
                  ),
                  const SizedBox(height: 6),
                  if (shown.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(t.noMatches, style: TextStyle(color: c.muted)),
                    )
                  else ...[
                    _group(t.selectAll, shown, key: const ValueKey('chooseAllHosts'), heading: false),
                    Divider(height: 1, color: c.line),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final group in groups) ...[
                            if (named)
                              _group(
                                group.isEmpty ? t.ungrouped : group,
                                shown.where((h) => h.group == group).toList(),
                                key: ValueKey('chooseGroup-$group'),
                              ),
                            for (final host in shown.where((h) => h.group == group))
                              CheckboxListTile(
                                key: ValueKey('chooseHost-${host.name}'),
                                dense: true,
                                controlAffinity: ListTileControlAffinity.leading,
                                contentPadding: EdgeInsetsDirectional.only(start: named ? 20 : 0),
                                value: _chosen.contains(host.id),
                                onChanged: (v) =>
                                    setState(() => v == true ? _chosen.add(host.id) : _chosen.remove(host.id)),
                                title: Text(host.name, style: TextStyle(fontSize: context.shape.text(14.5))),
                                subtitle: Text(
                                  host.label,
                                  textDirection: TextDirection.ltr,
                                  textAlign: Directionality.of(context) == TextDirection.rtl
                                      ? TextAlign.right
                                      : TextAlign.left,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('runOnChosen'),
          onPressed: _chosen.isEmpty && !widget.canBeNone
              ? null
              : () => Navigator.pop(context, [
                  for (final h in widget.hosts)
                    if (_chosen.contains(h.id)) h,
                ]),
          child: Text(widget.action(_chosen.length)),
        ),
      ],
    );
  }
}
