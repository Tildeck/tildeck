import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;

import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/command_store.dart';
import '../vault/outside_text.dart';
import '../vault/vault.dart';
import 'paste_dialog.dart' show confirmLines;
import 'search_box.dart';
import 'snippet_editor.dart';

List<String> recentCommands(TerminalSession session, {Iterable<String>? saved, int limit = 300}) {
  final seen = <String>{};
  return [
    for (final c in [...saved ?? session.commands.reversed, ...session.history.reversed].map(visibleCommand))
      if (!session.showsPassword(c) && seen.add(c)) c,
  ].take(limit).toList();
}

Future<void> showCommandHistory(
  BuildContext context,
  PersonalVault vault,
  TerminalSession session, {
  CommandStore? store,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 8),
              child: Text(AppLocalizations.of(context).commandsTitle, style: Theme.of(context).textTheme.titleLarge),
            ),
            Expanded(
              child: CommandList(vault: vault, session: session, store: store, onUsed: () => Navigator.pop(context)),
            ),
          ],
        ),
      ),
    ),
  ),
);

Future<void> confirmClearCommands(BuildContext context, PersonalVault vault, {CommandStore? store}) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final agreed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t.clearCommandsTitle),
      content: Text(t.clearCommandsBody),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmClearCommands'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.deleteAction),
        ),
      ],
    ),
  );
  if (agreed != true) return;
  await (store?.clear() ?? CommandStore.clearSaved(vault));
  messenger.showSnackBar(SnackBar(content: Text(t.commandsCleared)));
}

class CommandList extends StatefulWidget {
  const CommandList({super.key, required this.vault, required this.session, this.store, this.onUsed});

  final PersonalVault vault;
  final TerminalSession session;
  final CommandStore? store;

  final VoidCallback? onUsed;

  @override
  State<CommandList> createState() => _CommandListState();
}

class _CommandListState extends State<CommandList> {
  var _query = '';
  var _everyHost = false;
  final _shownCommands = <int, GlobalKey>{};

  void _use(void Function(String command) how, String command) {
    how(command);
    widget.session.panel?.focus();
    widget.onUsed?.call();
  }

  bool _isWhole(BuildContext shownCommand) {
    final text = shownCommand.findRenderObject()! as RenderParagraph;
    final list = Scrollable.of(shownCommand).context.findRenderObject()! as RenderBox;
    final place = MatrixUtils.transformRect(text.getTransformTo(list), Offset.zero & text.size);
    return !text.didExceedMaxLines && place.top >= 0 && place.bottom <= list.size.height;
  }

  Future<void> _run(BuildContext context, String command, GlobalKey shownCommand) async {
    if (!_isWhole(shownCommand.currentContext!)) {
      final t = AppLocalizations.of(context);
      final agreed = await confirmLines(context, command, title: t.runCommandTitle, action: t.runSnippet, runs: false);
      if (!agreed || !mounted) return;
    }
    _use(widget.session.runTogether, command);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final session = widget.session;
    final store = widget.store;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.vault, session]),
      builder: (context, _) {
        final hostId = session.container == null ? widget.vault.refNow(session.target.hostId) : null;
        final commands = store == null || !_everyHost
            ? [
                for (final command in recentCommands(
                  session,
                  saved: store == null || hostId == null || !store.isOn
                      ? null
                      : store.commands(hostId: hostId).map((saved) => saved.command),
                ))
                  (host: '', command: command),
              ]
            : [
                for (final saved in store.commands())
                  if (widget.vault.placeOf(saved.hostId)?.host case final host?
                      when !session.showsPassword(saved.command))
                    (host: host.name, command: saved.command),
              ];
        final shown = commands.where((x) => matchesWords(_query, [x.command, x.host])).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: SearchBox(
                fieldKey: const ValueKey('searchCommands'),
                hint: t.searchCommands,
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            if (store != null)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            key: const ValueKey('commandsHere'),
                            label: Text(t.commandsThisHost),
                            showCheckmark: false,
                            selected: !_everyHost,
                            onSelected: (_) => setState(() => _everyHost = false),
                          ),
                          ChoiceChip(
                            key: const ValueKey('commandsEverywhere'),
                            label: Text(t.commandsAllHosts),
                            showCheckmark: false,
                            selected: _everyHost,
                            onSelected: (_) => setState(() => _everyHost = true),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('clearCommands'),
                      tooltip: t.clearCommands,
                      iconSize: 20,
                      color: c.muted,
                      icon: const Icon(Icons.delete_sweep_outlined),
                      onPressed: () => confirmClearCommands(context, widget.vault, store: store),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          commands.isEmpty ? t.noCommandsYet : t.noMatches,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: c.muted, height: 1.5),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 12),
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final (:host, :command) = shown[i];
                        final shownCommand = _shownCommands[i] ??= GlobalKey();
                        return ListTile(
                          key: ValueKey('command-$i'),
                          dense: true,
                          contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                          title: Text(
                            command,
                            key: shownCommand,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textDirection: TextDirection.ltr,
                            textAlign: rtl ? TextAlign.right : TextAlign.left,
                            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                          ),
                          subtitle: host.isEmpty
                              ? null
                              : Text(
                                  host,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: c.muted),
                                ),
                          onTap: () => _use(session.complete, command),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                key: ValueKey('saveCommand-$i'),
                                tooltip: t.saveAsSnippet,
                                iconSize: 20,
                                visualDensity: VisualDensity.compact,
                                color: c.muted,
                                icon: const Icon(Icons.bookmark_add_outlined),
                                onPressed: () => showSnippetEditor(context, widget.vault, command: command),
                              ),
                              IconButton(
                                key: ValueKey('runCommand-$i'),
                                tooltip: t.runSnippet,
                                visualDensity: VisualDensity.compact,
                                color: c.brand,
                                icon: const Icon(Icons.play_arrow_rounded),
                                onPressed: () => _run(context, command, shownCommand),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}
