import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'file_texts.dart' show ltr;
import 'grouped_list.dart';
import 'session_tab.dart';
import 'status_bar_style.dart';

const sessionBarHeight = 52.0;

class SessionBar extends StatelessWidget {
  const SessionBar({
    super.key,
    required this.tab,
    required this.count,
    required this.others,
    required this.onBack,
    required this.onSwitcher,
    required this.onSwipe,
    required this.actions,
  });

  final SessionTab tab;
  final int count;
  final Iterable<SessionTab> others;
  final VoidCallback onBack;
  final VoidCallback onSwitcher;
  final ValueChanged<int> onSwipe;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return StatusBarStyle(
      over: c.desk,
      child: IconButtonTheme(
        data: IconButtonThemeData(
          style: IconButton.styleFrom(
            foregroundColor: c.deskMuted,
            minimumSize: const Size(40, sessionBarHeight),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        child: Material(
          color: c.desk,
          shape: Border(bottom: BorderSide(color: c.line)),
          child: SafeArea(
            bottom: false,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragEnd: (details) {
                final speed = details.primaryVelocity ?? 0;
                if (speed.abs() < 200) return;
                onSwipe((speed < 0) == rtl ? -1 : 1);
              },
              child: SizedBox(
                height: sessionBarHeight,
                child: Row(
                  children: [
                    IconButton(
                      key: const ValueKey('sessionBack'),
                      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                      icon: const BackButtonIcon(),
                      onPressed: onBack,
                    ),
                    Expanded(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([tab.changes, for (final other in others) other.changes]),
                        builder: (context, _) => _switcher(context, c),
                      ),
                    ),
                    ...actions,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _switcher(BuildContext context, TildeckColors c) {
    final t = AppLocalizations.of(context);
    final attention = others.any(TabAttention.needed);
    return Semantics(
      button: true,
      label: t.openSessionsTitle,
      child: InkWell(
        key: const ValueKey('sessionSwitcher'),
        borderRadius: BorderRadius.circular(10),
        onTap: onSwitcher,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
              TabMark(tab: tab, ring: c.desk, size: 24),
              const SizedBox(width: 10),
              Flexible(
                child: TabTitle(
                  tab: tab,
                  style: TextStyle(color: c.deskInk, fontWeight: FontWeight.w700, fontSize: 16),
                ),
              ),
              const SizedBox(width: 6),
              if (count > 1)
                Container(
                  key: const ValueKey('sessionCount'),
                  constraints: const BoxConstraints(minWidth: 20),
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: attention ? c.brandBright : Colors.transparent,
                    border: Border.all(color: attention ? c.brandBright : c.deskMuted, width: 1.5),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      color: attention ? c.desk : c.deskInk,
                      fontSize: 11.5,
                      height: 1,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                )
              else
                Icon(Icons.expand_more_rounded, size: 20, color: c.deskMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class SessionRow extends StatelessWidget {
  const SessionRow({
    super.key,
    required this.tab,
    required this.onTap,
    required this.onClose,
    required this.onMenu,
    this.selected = false,
  });

  final SessionTab tab;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final ValueChanged<Offset> onMenu;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return GestureDetector(
      onLongPressStart: (press) {
        Feedback.forLongPress(context);
        onMenu(press.globalPosition);
      },
      onSecondaryTapUp: (tap) => onMenu(tap.globalPosition),
      child: ListenableBuilder(listenable: tab.changes, builder: (context, _) => _row(t, c)),
    );
  }

  Widget _row(AppLocalizations t, TildeckColors c) => ListTile(
    minTileHeight: 64,
    selected: selected,
    selectedColor: c.ink,
    selectedTileColor: c.brand.withValues(alpha: 0.12),
    contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
    leading: TabMark(tab: tab, ring: c.raised, size: 34),
    title: Row(
      children: [
        Flexible(
          child: TabTitle(
            tab: tab,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        if (TabAttention.needed(tab)) ...[const SizedBox(width: 8), TabAttention(tab: tab)],
      ],
    ),
    subtitle: Text(
      [
        if (tab is FilesTab) t.filesTitle,
        if (tab is DatabasesTab) t.databasesTitle,
        tabStatus(t, tab),
        if (tab.program case final program?) ltr(program),
      ].join('  ·  '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: tab.failed && tab.reconnectIn == null ? c.danger : c.muted, fontSize: 13),
    ),
    trailing: IconButton(tooltip: t.closeSession, icon: const Icon(Icons.close_rounded, size: 20), onPressed: onClose),
    onTap: onTap,
  );
}

Future<void> showSessionSwitcher(
  BuildContext context, {
  required Listenable changes,
  required List<SessionTab> Function() tabs,
  required SessionTab? Function() current,
  required ValueChanged<SessionTab> onSelect,
  required Future<void> Function(SessionTab tab) onClose,
  required void Function(SessionTab tab, Offset at) onMenu,
  required VoidCallback onNew,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) {
    final t = AppLocalizations.of(sheet);
    final c = sheet.colors;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.7),
        child: ListenableBuilder(
          listenable: changes,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
                child: Text(
                  t.openSessionsTitle,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: GroupedList(
                    indent: 66,
                    children: [
                      for (final (i, tab) in tabs().indexed)
                        SessionRow(
                          key: ValueKey('switch-$i'),
                          tab: tab,
                          selected: tab == current(),
                          onTap: () {
                            Navigator.pop(sheet);
                            onSelect(tab);
                          },
                          onMenu: (at) {
                            Navigator.pop(sheet);
                            onMenu(tab, at);
                          },
                          onClose: () async {
                            await onClose(tab);
                            if (sheet.mounted && tabs().isEmpty) Navigator.pop(sheet);
                          },
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: GroupedList(
                  children: [
                    ListTile(
                      key: const ValueKey('switchNew'),
                      leading: SizedBox.square(dimension: 34, child: Icon(Icons.add_rounded, color: c.brand)),
                      title: Text(
                        t.newConnection,
                        style: TextStyle(color: c.brand, fontWeight: FontWeight.w700),
                      ),
                      onTap: () {
                        Navigator.pop(sheet);
                        onNew();
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  },
);
