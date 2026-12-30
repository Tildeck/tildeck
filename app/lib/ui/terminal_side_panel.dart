import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/containers.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/command_store.dart';
import '../vault/vault.dart';
import 'command_history.dart';
import 'log_tabs.dart';
import 'pane_grid.dart' show ResizeDivider;
import 'containers_view.dart' show OpenContainer;
import 'server_usage_view.dart';
import 'snippet_list.dart';
import 'terminal_appearance.dart';
import 'terminal_colors.dart';
import 'terminal_key_bar.dart' show TerminalKeypad;

enum SidePanelView { snippets, commands, usage, appearance, logs, keypad }

class TerminalSidePanel extends StatelessWidget {
  const TerminalSidePanel({
    super.key,
    required this.vault,
    required this.store,
    required this.session,
    required this.view,
    required this.onView,
    required this.onSnippet,
    required this.onContainer,
    required this.onDatabase,
    required this.onFiles,
    required this.onClose,
    required this.onResize,
    required this.onResized,
    required this.onUsualWidth,
    this.over = false,
    this.hasKeypad = false,
    this.onKeyBar,
    this.logs,
  });

  final PersonalVault vault;
  final CommandStore store;
  final TerminalSession session;
  final SidePanelView view;
  final ValueChanged<SidePanelView> onView;
  final ValueChanged<SnippetChoice> onSnippet;
  final OpenContainer onContainer;
  final ValueChanged<ServerContainer> onDatabase;
  final ValueChanged<String> onFiles;
  final VoidCallback onClose;
  final VoidCallback? onKeyBar;
  final bool over;
  final bool hasKeypad;
  final Widget? logs;
  final ValueChanged<double> onResize;
  final VoidCallback onResized;
  final VoidCallback onUsualWidth;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: vault,
    builder: (context, _) => InTerminalColors(
      theme: sessionTheme(vault, session).theme,
      child: Builder(
        builder: (context) => Stack(
          children: [
            Positioned.fill(child: _panel(context)),
            PositionedDirectional(
              top: 0,
              bottom: 0,
              start: 0,
              child: ResizeDivider(
                key: const ValueKey('sidePanelEdge'),
                vertical: true,
                onDrag: onResize,
                onDropped: onResized,
                onReset: onUsualWidth,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  bool get _hasUsage => session.usage != null || view == SidePanelView.usage;

  Widget _segments(AppLocalizations t) => SegmentedButton<SidePanelView>(
    showSelectedIcon: false,
    style: SegmentedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      textStyle: const TextStyle(fontFamily: 'Heebo', fontWeight: FontWeight.w600, fontSize: 13),
    ),
    segments: [
      for (final (view, icon, name) in [
        (SidePanelView.snippets, Icons.code_rounded, t.snippetsTitle),
        (SidePanelView.commands, Icons.history_rounded, t.commandsTitle),
        if (_hasUsage) (SidePanelView.usage, Icons.monitor_heart_outlined, t.usageTitle),
        (SidePanelView.appearance, Icons.palette_outlined, t.appearanceShort),
        if (logs != null) (SidePanelView.logs, Icons.article_outlined, t.logsTitle),
        if (hasKeypad) (SidePanelView.keypad, Icons.apps_rounded, t.keypadKeys),
      ])
        hasKeypad || logs != null || _hasUsage
            ? ButtonSegment(value: view, icon: Icon(icon, size: 20), tooltip: name)
            : ButtonSegment(value: view, label: Text(name)),
    ],
    selected: {view},
    onSelectionChanged: (v) => onView(v.single),
  );

  Widget _panel(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Material(
      key: const ValueKey('terminalSidePanel'),
      color: c.surface,
      elevation: over ? 12 : 0,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: ResizeDivider.thickness),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
              child: Row(
                children: [
                  Expanded(
                    child: ListenableBuilder(listenable: session, builder: (_, _) => _segments(t)),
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
                  final usable =
                      session.state == SessionState.connected ||
                      switch (view) {
                        SidePanelView.appearance || SidePanelView.logs => true,
                        _ => false,
                      };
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
                  SidePanelView.snippets => SnippetList(
                    vault: vault,
                    sharedVault: session.target.sharedVault,
                    onChoice: onSnippet,
                  ),
                  SidePanelView.commands => CommandList(
                    key: ObjectKey(session),
                    vault: vault,
                    session: session,
                    store: store,
                  ),
                  SidePanelView.usage => ServerUsage(
                    key: ObjectKey(session),
                    session: session,
                    onContainer: onContainer,
                    onDatabase: onDatabase,
                    onFiles: onFiles,
                  ),
                  SidePanelView.appearance => AppearanceList(vault: vault, session: session, onKeyBar: onKeyBar),
                  SidePanelView.logs => _LogsBeside(key: ObjectKey(session), logs: logs!),
                  SidePanelView.keypad => TerminalKeypad(
                    modifiers: session.modifiers,
                    fills: true,
                    arrowSlide: session.panel?.arrows(),
                    onKey: (key) => session.panel?.press(key),
                  ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogsBeside extends StatelessWidget {
  const _LogsBeside({super.key, required this.logs});

  final Widget logs;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => MediaQuery(
      data: MediaQuery.of(context).copyWith(size: box.biggest),
      child: Theme(
        data: Theme.of(
          context,
        ).copyWith(appBarTheme: Theme.of(context).appBarTheme.copyWith(toolbarHeight: 52, titleSpacing: 12)),
        child: LogPages(first: logs),
      ),
    ),
  );
}
