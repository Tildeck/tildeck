import 'dart:math' show min;

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/pane_tree.dart';
import '../theme.dart';
import 'session_tab.dart';
import 'tab_strip.dart';

class PaneHeader extends StatelessWidget {
  const PaneHeader({
    super.key,
    required this.tab,
    required this.number,
    required this.active,
    required this.large,
    required this.receives,
    required this.onSelect,
    required this.onReceives,
    required this.onLarge,
    required this.onTakeOut,
    required this.onMenu,
    required this.onClose,
  });

  static const height = 32.0;
  static const _roomForAll = 320.0;
  static const _roomForSome = 170.0;

  final TerminalTab tab;
  final int number;
  final bool active;
  final bool large;
  final bool? receives;
  final VoidCallback onSelect;
  final ValueChanged<bool> onReceives;
  final VoidCallback onLarge;
  final VoidCallback onTakeOut;
  final ValueChanged<Offset> onMenu;
  final VoidCallback onClose;

  Widget _title(BuildContext context, Color ground) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Draggable<StripTab>(
      key: ValueKey('paneHandle-$number'),
      data: tab,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: DraggedTab(tab: tab),
      ),
      child: Tooltip(
        message: t.movePane,
        waitDuration: const Duration(milliseconds: 600),
        triggerMode: TooltipTriggerMode.manual,
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: Row(
            children: [
              const SizedBox(width: 10),
              TabMark(tab: tab, ring: ground, size: 16),
              const SizedBox(width: 8),
              Flexible(
                child: TabLabel(
                  tab: tab,
                  style: TextStyle(
                    color: active ? c.ink : c.muted,
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
              if (TabAttention.needed(tab)) ...[const SizedBox(width: 6), TabAttention(tab: tab)],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final ground = active ? Color.alphaBlend(c.brand.withValues(alpha: 0.12), c.surface) : c.tabBand;
    return ListenableBuilder(
      listenable: tab.changes,
      builder: (context, _) => Material(
        color: ground,
        child: SizedBox(
          height: height,
          child: LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                Expanded(
                  child: Listener(
                    onPointerDown: active ? null : (_) => onSelect(),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onSecondaryTapUp: (details) => onMenu(details.globalPosition),
                      onDoubleTap: onLarge,
                      child: _title(context, ground),
                    ),
                  ),
                ),
                if (receives case final receives?)
                  PaneButton(
                    key: ValueKey('paneReceives-$number'),
                    icon: receives ? Icons.cell_tower : Icons.portable_wifi_off_rounded,
                    color: receives ? c.danger : c.muted,
                    name: receives ? t.leaveOutOfTyping : t.includeInTyping,
                    onTap: (_) => onReceives(!receives),
                  ),
                if (box.maxWidth >= _roomForAll) ...[
                  PaneButton(
                    key: ValueKey('paneLarge-$number'),
                    icon: large ? Icons.vertical_split_outlined : Icons.open_in_full_rounded,
                    name: large ? t.splitView : t.focusView,
                    onTap: (_) => onLarge(),
                  ),
                  PaneButton(
                    key: ValueKey('paneRemove-$number'),
                    icon: Icons.open_in_new_rounded,
                    name: t.removeFromSplit,
                    onTap: (_) => onTakeOut(),
                  ),
                ],
                if (box.maxWidth >= _roomForSome) ...[
                  PaneButton(
                    key: ValueKey('paneMenu-$number'),
                    icon: Icons.more_vert_rounded,
                    name: t.moreActions,
                    onTap: onMenu,
                  ),
                  PaneButton(
                    key: ValueKey('paneClose-$number'),
                    icon: Icons.close_rounded,
                    name: t.closeSession,
                    onTap: (_) => onClose(),
                  ),
                ],
                const SizedBox(width: 2),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PaneButton extends StatelessWidget {
  const PaneButton({super.key, required this.icon, required this.name, required this.onTap, this.color});

  final IconData icon;
  final String name;
  final ValueChanged<Offset> onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: name,
    child: InkWell(
      canRequestFocus: false,
      borderRadius: BorderRadius.circular(6),
      onTap: () => onTap((context.findRenderObject()! as RenderBox).localToGlobal(const Offset(0, PaneHeader.height))),
      child: SizedBox(
        width: 28,
        height: PaneHeader.height,
        child: Icon(icon, size: 16, color: color ?? context.colors.muted),
      ),
    ),
  );
}

class PaneDropSides extends StatefulWidget {
  const PaneDropSides({super.key, required this.accepts, required this.onDrop});

  final bool Function(StripTab dragged) accepts;
  final void Function(TerminalTab dragged, PaneSide side) onDrop;

  @override
  State<PaneDropSides> createState() => _PaneDropSidesState();
}

class _PaneDropSidesState extends State<PaneDropSides> {
  PaneSide? _over;

  PaneSide _sideAt(Offset pointer) {
    final box = context.findRenderObject()! as RenderBox;
    final at = box.globalToLocal(pointer);
    final x = at.dx / box.size.width, y = at.dy / box.size.height;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final distances = {
      PaneSide.start: ltr ? x : 1 - x,
      PaneSide.end: ltr ? 1 - x : x,
      PaneSide.above: y,
      PaneSide.below: 1 - y,
    };
    return distances.keys.reduce((near, side) => distances[side]! < distances[near]! ? side : near);
  }

  void _show(PaneSide? side) {
    if (side != _over) setState(() => _over = side);
  }

  @override
  Widget build(BuildContext context) => DragTarget<StripTab>(
    onWillAcceptWithDetails: (drag) => widget.accepts(drag.data),
    onMove: (drag) => _show(widget.accepts(drag.data) ? _sideAt(drag.offset) : null),
    onLeave: (_) => _show(null),
    onAcceptWithDetails: (drag) {
      final side = _sideAt(drag.offset);
      _show(null);
      if (drag.data case final TerminalTab dragged) widget.onDrop(dragged, side);
    },
    builder: (context, _, _) => IgnorePointer(
      child: SizedBox.expand(
        child: switch (_over) {
          null => null,
          final side => Align(
            alignment: switch (side) {
              PaneSide.start => AlignmentDirectional.centerStart,
              PaneSide.end => AlignmentDirectional.centerEnd,
              PaneSide.above => Alignment.topCenter,
              PaneSide.below => Alignment.bottomCenter,
            },
            child: FractionallySizedBox(
              widthFactor: side.axis == Axis.horizontal ? 0.5 : 1,
              heightFactor: side.axis == Axis.vertical ? 0.5 : 1,
              child: ColoredBox(
                key: ValueKey('dropSide-${side.name}'),
                color: context.colors.brand.withValues(alpha: 0.24),
              ),
            ),
          ),
        },
      ),
    ),
  );
}

class PaneList extends StatelessWidget {
  const PaneList({
    super.key,
    required this.tabs,
    required this.current,
    required this.receiving,
    required this.onSelect,
    required this.onReceives,
    required this.onMenu,
  });

  static const width = 232.0;

  final List<TerminalTab> tabs;
  final SessionTab? current;
  final Set<TerminalTab> receiving;
  final ValueChanged<TerminalTab> onSelect;
  final void Function(TerminalTab tab, bool on) onReceives;
  final void Function(TerminalTab tab, Offset at) onMenu;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: const ValueKey('paneList'),
      width: min(width, MediaQuery.sizeOf(context).width * 0.25),
      decoration: BoxDecoration(
        color: c.tabBand,
        border: BorderDirectional(start: BorderSide(color: c.line)),
      ),
      child: ListView(
        padding: const EdgeInsets.all(8),
        children: [for (final (i, tab) in tabs.indexed) _row(context, i, tab)],
      ),
    );
  }

  Widget _row(BuildContext context, int i, TerminalTab tab) => ListenableBuilder(
    listenable: tab.changes,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final c = context.colors;
      final on = tab == current;
      final typed = receiving.contains(tab);
      final ground = on ? c.raised : c.tabBand;
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Material(
          color: on ? ground : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
            side: BorderSide(
              color: typed
                  ? c.danger
                  : on
                  ? c.brand
                  : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: InkWell(
            key: ValueKey('paneRow-$i'),
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(9),
            onTap: () => onSelect(tab),
            onSecondaryTapUp: (details) => onMenu(tab, details.globalPosition),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(10, 7, 4, 7),
              child: Row(
                children: [
                  TabMark(tab: tab, ring: ground, size: 24),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TabTitle(
                          tab: tab,
                          style: TextStyle(
                            color: c.ink,
                            fontSize: context.shape.text(13.5),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          tab.program ?? tabStatus(t, tab),
                          textDirection: tab.program == null ? null : TextDirection.ltr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  if (TabAttention.needed(tab)) ...[const SizedBox(width: 6), TabAttention(tab: tab)],
                  if (receiving.isNotEmpty)
                    PaneButton(
                      key: ValueKey('rowReceives-$i'),
                      icon: typed ? Icons.cell_tower : Icons.portable_wifi_off_rounded,
                      color: typed ? c.danger : c.muted,
                      name: typed ? t.leaveOutOfTyping : t.includeInTyping,
                      onTap: (_) => onReceives(tab, !typed),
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
