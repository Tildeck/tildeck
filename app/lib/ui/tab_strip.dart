import 'dart:async';

import 'package:clock/clock.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show GestureBinding, PointerScrollEvent, PointerSignalEvent, kDoubleTapTimeout, kMiddleMouseButton;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'session_tab.dart';
import 'window_frame.dart';

const tabBarHeight = 44.0;

void revealInStrip(BuildContext tab) {
  for (final policy in const [
    ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ScrollPositionAlignmentPolicy.keepVisibleAtStart,
  ]) {
    Scrollable.ensureVisible(tab, duration: const Duration(milliseconds: 160), alignmentPolicy: policy);
  }
}

class TabStrip extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.tabs,
    required this.current,
    required this.unsaved,
    required this.onSaveChanges,
    required this.onSelect,
    required this.onClose,
    required this.onRename,
    required this.onMenu,
    required this.onMove,
    required this.canGroup,
    required this.onGroup,
    required this.onNew,
    required this.onAll,
    this.takesFiles = false,
  });

  final List<StripTab> tabs;
  final StripTab? current;
  final Set<StripTab> unsaved;
  final void Function(WorkspaceTab tab) onSaveChanges;
  final ValueChanged<StripTab> onSelect;
  final ValueChanged<StripTab> onClose;
  final ValueChanged<StripTab> onRename;
  final void Function(StripTab tab, Offset at) onMenu;
  final void Function(StripTab tab, StripTab beside, {required bool after}) onMove;
  final bool Function(StripTab dragged, StripTab onto) canGroup;
  final void Function(TerminalTab dragged, StripTab onto) onGroup;
  final VoidCallback onNew;
  final VoidCallback onAll;
  final bool takesFiles;

  @override
  State<TabStrip> createState() => _TabStripState();
}

enum _Drop { before, onto, after }

class _TabStripState extends State<TabStrip> {
  static const _holdToOpen = Duration(milliseconds: 500);
  static const _buttonsRoom = 48.0;
  static const _roomForArrows = 360.0;

  final _tabKeys = <StripTab, GlobalKey>{};
  final _scroll = ScrollController();
  var _tabsWidth = 0.0;
  var _shownWidth = 0.0;
  ({StripTab tab, _Drop at})? _dropAt;
  ({StripTab tab, Timer timer})? _heldOver;
  StripTab? _revealed;

  @override
  void dispose() {
    _heldOver?.timer.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _holdOver(StripTab? tab) {
    if (tab == _heldOver?.tab) return;
    _heldOver?.timer.cancel();
    _heldOver = tab == null
        ? null
        : (
            tab: tab,
            timer: Timer(_holdToOpen, () {
              if (widget.tabs.contains(tab) && tab != widget.current) widget.onSelect(tab);
            }),
          );
  }

  void _holdFilesOver(Offset pointer) => _holdOver(
    widget.tabs.where((tab) {
      final box = _tabKeys[tab]?.currentContext?.findRenderObject() as RenderBox?;
      return box != null && box.size.contains(box.globalToLocal(pointer));
    }).firstOrNull,
  );

  void _scrollBy(double distance, {bool animate = false}) {
    final position = _scroll.position;
    final to = (position.pixels + distance).clamp(position.minScrollExtent, position.maxScrollExtent);
    if (to == position.pixels) return;
    animate
        ? _scroll.animateTo(to, duration: const Duration(milliseconds: 200), curve: Curves.easeOut)
        : _scroll.jumpTo(to);
  }

  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (event) => _scrollBy((event as PointerScrollEvent).scrollDelta.dy),
    );
  }

  bool _onMetrics(ScrollMetricsNotification notification) {
    final width = notification.metrics.maxScrollExtent + notification.metrics.viewportDimension;
    if (width != _tabsWidth) setState(() => _tabsWidth = width);
    if (notification.metrics.viewportDimension != _shownWidth) {
      _shownWidth = notification.metrics.viewportDimension;
      _revealed = null;
      _revealCurrent();
    }
    return false;
  }

  GlobalKey _keyOf(StripTab tab) => _tabKeys.putIfAbsent(tab, GlobalKey.new);

  void _revealCurrent() {
    final current = widget.current;
    if (current == _revealed) return;
    _revealed = current;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _tabKeys[current]?.currentContext;
      if (at != null && at.mounted) revealInStrip(at);
    });
  }

  _Drop _dropOf(StripTab dragged, StripTab tab, Offset pointer) {
    final box = _keyOf(tab).currentContext!.findRenderObject()! as RenderBox;
    final across = box.globalToLocal(pointer).dx / box.size.width;
    if (across > 0.3 && across < 0.7 && widget.canGroup(dragged, tab)) return _Drop.onto;
    return across > 0.5 == (Directionality.of(context) == TextDirection.ltr) ? _Drop.after : _Drop.before;
  }

  Widget _tab(int i, StripTab tab) => ListenableBuilder(
    listenable: tab.changes,
    builder: (context, _) {
      final c = context.colors;
      final on = tab == widget.current;
      final browserTab = _BrowserTab(
        key: ValueKey('tab-$i'),
        on: on,
        onTap: () => widget.onSelect(tab),
        onRename: tab is TerminalTab || tab is WorkspaceTab ? () => widget.onRename(tab) : null,
        onClose: () => widget.onClose(tab),
        onMenu: (at) => widget.onMenu(tab, at),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TabMark(tab: tab, ring: on ? c.page : c.tabBand),
            const SizedBox(width: 9),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: tab.program == null ? 180 : 240),
              child: TabLabel(
                tab: tab,
                style: TextStyle(
                  color: on || tab.unread ? c.ink : c.muted,
                  fontWeight: on || tab.unread ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            if (TabAttention.needed(tab)) ...[const SizedBox(width: 7), TabAttention(tab: tab)],
            if (tab is WorkspaceTab && widget.unsaved.contains(tab))
              _UnsavedDot(onTap: () => widget.onSaveChanges(tab)),
            const SizedBox(width: 2),
          ],
        ),
      );
      return Draggable<StripTab>(
        key: ValueKey('tabDrag-$i'),
        data: tab,
        affinity: defaultTargetPlatform == TargetPlatform.android ? Axis.vertical : null,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: FractionalTranslation(
          translation: const Offset(-0.5, -0.5),
          child: DraggedTab(tab: tab),
        ),
        child: TabTooltip(tab: tab, child: browserTab),
      );
    },
  );

  bool _accepts(StripTab dragged, StripTab tab) =>
      dragged != tab && (dragged is TerminalTab || widget.tabs.contains(dragged));

  Widget _reorderable(int i, StripTab tab) {
    final c = context.colors;
    return DragTarget<StripTab>(
      key: _keyOf(tab),
      onWillAcceptWithDetails: (drag) => _accepts(drag.data, tab),
      onMove: (drag) {
        _holdOver(tab);
        if (!_accepts(drag.data, tab)) return;
        final at = (tab: tab, at: _dropOf(drag.data, tab, drag.offset));
        if (at != _dropAt) setState(() => _dropAt = at);
      },
      onLeave: (_) {
        _holdOver(null);
        setState(() => _dropAt = null);
      },
      onAcceptWithDetails: (drag) {
        final dragged = drag.data;
        final at = _dropOf(dragged, tab, drag.offset);
        _holdOver(null);
        setState(() => _dropAt = null);
        at == _Drop.onto && dragged is TerminalTab
            ? widget.onGroup(dragged, tab)
            : widget.onMove(dragged, tab, after: at == _Drop.after);
      },
      builder: (context, _, _) {
        final at = _dropAt;
        return Stack(
          children: [
            _tab(i, tab),
            if (at != null && at.tab == tab && at.at == _Drop.onto)
              Positioned.fill(
                key: const ValueKey('tabGroupHint'),
                right: 2,
                left: 2,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.18),
                      border: Border.all(color: c.brand, width: 2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              )
            else if (at != null && at.tab == tab)
              PositionedDirectional(
                key: const ValueKey('tabDropLine'),
                top: 4,
                bottom: 4,
                start: at.at == _Drop.after ? null : 0,
                end: at.at == _Drop.after ? 0 : null,
                width: 3,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: c.brand, borderRadius: BorderRadius.circular(2)),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    _tabKeys.removeWhere((tab, _) => !widget.tabs.contains(tab));
    _revealCurrent();
    Widget button(String key, IconData icon, String tooltip, VoidCallback? onPressed) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, bottom: 4),
      child: TitleBarControl(
        child: IconButton(
          key: ValueKey(key),
          tooltip: tooltip,
          visualDensity: VisualDensity.compact,
          iconSize: 20,
          icon: Icon(icon),
          onPressed: onPressed,
        ),
      ),
    );
    final tabs = Listener(
      onPointerSignal: _onWheel,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [for (final (i, tab) in widget.tabs.indexed) TitleBarControl(child: _reorderable(i, tab))],
          ),
        ),
      ),
    );
    final strip = Container(
      height: tabBarHeight,
      decoration: BoxDecoration(
        color: c.tabBand,
        border: Border(bottom: BorderSide(color: c.cardLine)),
      ),
      padding: const EdgeInsetsDirectional.only(start: 8, top: 6, end: 8),
      child: LayoutBuilder(
        builder: (context, box) {
          final overflows = _tabsWidth > box.maxWidth - _buttonsRoom;
          final withArrows = overflows && box.maxWidth >= _roomForArrows;
          return Row(
            children: [
              if (withArrows)
                ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, _) => button(
                    'tabsBack',
                    Icons.chevron_left_rounded,
                    t.earlierTabs,
                    _canScroll(-1) ? () => _page(-1) : null,
                  ),
                ),
              Flexible(key: const ValueKey('tabsArea'), child: tabs),
              if (withArrows)
                ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, _) => button(
                    'tabsForward',
                    Icons.chevron_right_rounded,
                    t.laterTabs,
                    _canScroll(1) ? () => _page(1) : null,
                  ),
                ),
              if (overflows) button('allTabs', Icons.expand_more_rounded, t.allTabs, widget.onAll),
              button('newTab', Icons.add_rounded, t.newConnection, widget.onNew),
            ],
          );
        },
      ),
    );
    return DropTarget(
      enable: widget.takesFiles,
      onDragUpdated: (detail) => _holdFilesOver(detail.globalPosition),
      onDragExited: (_) => _holdOver(null),
      onDragDone: (_) => _holdOver(null),
      child: strip,
    );
  }

  bool _canScroll(int way) {
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return true;
    final position = _scroll.position;
    return way < 0 ? position.pixels > position.minScrollExtent : position.pixels < position.maxScrollExtent;
  }

  void _page(int way) => _scrollBy(way * _scroll.position.viewportDimension * 0.7, animate: true);
}

class _UnsavedDot extends StatelessWidget {
  const _UnsavedDot({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: AppLocalizations.of(context).workspaceUnsaved,
    child: InkWell(
      key: const ValueKey('workspaceUnsaved'),
      canRequestFocus: false,
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(shape: BoxShape.circle, color: context.colors.muted),
        ),
      ),
    ),
  );
}

class DraggedTab extends StatelessWidget {
  const DraggedTab({super.key, required this.tab});

  final StripTab tab;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.brand,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: TabTitle(
          tab: tab,
          style: TextStyle(color: c.brandContrast, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

class _BrowserTab extends StatefulWidget {
  const _BrowserTab({
    super.key,
    required this.on,
    required this.onTap,
    required this.onClose,
    required this.onMenu,
    required this.child,
    this.onRename,
  });

  final bool on;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback? onRename;
  final void Function(Offset at) onMenu;
  final Widget child;

  @override
  State<_BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends State<_BrowserTab> {
  bool _hover = false;
  DateTime? _lastTap;
  Offset _pressedAt = Offset.zero;

  void _tap() {
    final now = clock.now();
    final again = _lastTap != null && now.difference(_lastTap!) < kDoubleTapTimeout;
    _lastTap = again ? null : now;
    again ? widget.onRename?.call() : widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    const radius = BorderRadius.vertical(top: Radius.circular(9));
    final closable = widget.on || _hover;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 2),
      child: Listener(
        onPointerDown: (event) {
          _pressedAt = event.position;
          if (event.buttons == kMiddleMouseButton) widget.onClose();
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: widget.on
                  ? c.page
                  : _hover
                  ? c.raised.withValues(alpha: 0.7)
                  : Colors.transparent,
              borderRadius: radius,
            ),
            foregroundDecoration: BoxDecoration(
              border: widget.on ? Border(top: BorderSide(color: c.brand, width: 2)) : null,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: radius,
                canRequestFocus: false,
                onTap: _tap,
                onLongPress: () => widget.onMenu(_pressedAt),
                onSecondaryTapUp: (details) => widget.onMenu(details.globalPosition),
                child: Semantics(
                  selected: widget.on,
                  child: KeyedSubtree(
                    key: widget.on ? const ValueKey('shownTab') : null,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          widget.child,
                          IgnorePointer(
                            ignoring: !closable,
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 120),
                              opacity: closable ? 1 : 0,
                              child: IconButton(
                                tooltip: t.closeSession,
                                visualDensity: VisualDensity.compact,
                                iconSize: 15,
                                color: c.muted,
                                icon: const Icon(Icons.close_rounded),
                                onPressed: widget.onClose,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
