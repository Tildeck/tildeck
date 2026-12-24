import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/command_store.dart';
import '../vault/vault.dart';
import 'command_history.dart';
import 'snippet_list.dart';
import 'terminal_appearance.dart';

enum SidePanelView { snippets, commands, appearance }

class TerminalSidePanel extends StatelessWidget {
  const TerminalSidePanel({
    super.key,
    required this.vault,
    required this.store,
    required this.session,
    required this.view,
    required this.onView,
    required this.onSnippet,
    required this.onClose,
    this.onKeyBar,
  });

  static const width = 340.0;

  final Vault vault;
  final CommandStore store;
  final TerminalSession session;
  final SidePanelView view;
  final ValueChanged<SidePanelView> onView;
  final ValueChanged<SnippetChoice> onSnippet;
  final VoidCallback onClose;
  final VoidCallback? onKeyBar;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Container(
      key: const ValueKey('terminalSidePanel'),
      width: width,
      decoration: BoxDecoration(
        border: BorderDirectional(start: BorderSide(color: c.line)),
      ),
      child: Material(
        color: c.surface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<SidePanelView>(
                      showSelectedIcon: false,
                      style: SegmentedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 13),
                      ),
                      segments: [
                        ButtonSegment(value: SidePanelView.snippets, label: Text(t.snippetsTitle)),
                        ButtonSegment(value: SidePanelView.commands, label: Text(t.commandsTitle)),
                        ButtonSegment(value: SidePanelView.appearance, label: Text(t.appearanceShort)),
                      ],
                      selected: {view},
                      onSelectionChanged: (v) => onView(v.single),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('closeSidePanel'),
                    tooltip: t.close,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: session,
                builder: (context, child) {
                  final usable = session.state == SessionState.connected || view == SidePanelView.appearance;
                  return IgnorePointer(
                    ignoring: !usable,
                    child: AnimatedOpacity(
                      opacity: usable ? 1 : 0.45,
                      duration: const Duration(milliseconds: 150),
                      child: child,
                    ),
                  );
                },
                child: switch (view) {
                  SidePanelView.snippets => SnippetList(vault: vault, onChoice: onSnippet),
                  SidePanelView.commands => CommandList(
                    key: ObjectKey(session),
                    vault: vault,
                    session: session,
                    store: store,
                  ),
                  SidePanelView.appearance => AppearanceList(vault: vault, session: session, onKeyBar: onKeyBar),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
