import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';

class TouchSelection extends StatefulWidget {
  const TouchSelection({
    super.key,
    required this.view,
    required this.terminal,
    required this.controller,
    required this.scroll,
    required this.at,
    required this.onCopy,
    required this.onPaste,
    required this.onSelectAll,
    required this.onOpenLink,
    this.onAttach,
    this.onPassword,
  });

  final GlobalKey<TerminalViewState> view;
  final Terminal terminal;
  final TerminalController controller;
  final ScrollController scroll;
  final Offset at;
  final VoidCallback onCopy;
  final VoidCallback? onPaste;
  final VoidCallback onSelectAll;
  final VoidCallback? onOpenLink;
  final VoidCallback? onAttach;
  final VoidCallback? onPassword;

  @override
  State<TouchSelection> createState() => _TouchSelectionState();
}

class _TouchSelectionState extends State<TouchSelection> {
  Timer? _edgeScroll;
  Offset _finger = Offset.zero;
  Offset _fingerToCell = Offset.zero;
  CellOffset? _fixed;

  RenderTerminal get _render => widget.view.currentState!.renderTerminal;

  @override
  void initState() {
    super.initState();
    widget.terminal.addListener(_outputArrived);
  }

  void _outputArrived() => setState(() {});

  @override
  void dispose() {
    widget.terminal.removeListener(_outputArrived);
    _edgeScroll?.cancel();
    super.dispose();
  }

  void _grab({required bool start, required Offset finger}) {
    final selection = widget.controller.selection?.normalized;
    if (selection == null) return;
    final end = selection.end;
    _fixed = start
        ? (end.x > 0 ? CellOffset(end.x - 1, end.y) : CellOffset(widget.terminal.viewWidth - 1, end.y - 1))
        : selection.begin;
    _finger = finger;
    final box = _render;
    final middle = Offset(start ? box.cellSize.width / 2 : -box.cellSize.width / 2, box.lineHeight / 2);
    _fingerToCell = _edge(selection, start: start) + middle - box.globalToLocal(finger);
    setState(() {});
  }

  Offset _edge(BufferRange selection, {required bool start}) {
    if (start) return _render.getOffset(selection.begin);
    final end = selection.end;
    return _render.getOffset(
      end.x == 0 && end.y > selection.begin.y ? CellOffset(widget.terminal.viewWidth, end.y - 1) : end,
    );
  }

  void _drag(Offset finger) {
    _finger = finger;
    _extend();
    final y = _render.globalToLocal(finger).dy;
    final past = y < 0
        ? -1
        : y > _render.size.height
        ? 1
        : 0;
    if (past == 0) {
      _edgeScroll?.cancel();
      _edgeScroll = null;
    } else {
      _edgeScroll ??= Timer.periodic(const Duration(milliseconds: 60), (_) {
        final below = _render.globalToLocal(_finger).dy > 0;
        widget.view.currentState?.scrollBy(below ? _render.lineHeight : -_render.lineHeight);
        _extend();
      });
    }
  }

  void _extend() {
    final fixed = _fixed;
    if (fixed == null) return;
    final box = _render;
    final at = box.globalToLocal(_finger) + _fingerToCell;
    box.selectBetween(fixed, box.getCellOffset(Offset(at.dx, at.dy.clamp(0.0, box.size.height - 1))));
  }

  void _release() {
    _edgeScroll?.cancel();
    _edgeScroll = null;
    setState(() => _fixed = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.controller, widget.scroll]),
    builder: (context, _) {
      final state = widget.view.currentState;
      final own = context.findRenderObject() as RenderBox?;
      if (state == null) return const SizedBox.shrink();
      final box = state.renderTerminal;
      if (!box.attached || !box.hasSize) return const SizedBox.shrink();
      final shift = own != null && own.hasSize
          ? box.localToGlobal(Offset.zero) - own.localToGlobal(Offset.zero)
          : Offset.zero;
      final selection = widget.controller.selection?.normalized;
      final height = box.size.height;
      final line = box.lineHeight;

      final Offset top, bottom;
      if (selection == null) {
        top = widget.at;
        bottom = widget.at + Offset(0, line);
      } else {
        top = _edge(selection, start: true);
        bottom = _edge(selection, start: false) + Offset(0, line);
      }
      final middle = selection != null && selection.begin.y != selection.end.y
          ? box.size.width / 2
          : (top.dx + bottom.dx) / 2;

      Widget handle(TextSelectionHandleType type, Offset at, {required bool start}) {
        final size = materialTextSelectionControls.getHandleSize(line);
        final anchor = materialTextSelectionControls.getHandleAnchor(type, line);
        const reach = 12.0;
        return Positioned(
          left: (at.dx + shift.dx - anchor.dx).clamp(0.0, box.size.width - size.width) - reach,
          top: at.dy + shift.dy - anchor.dy,
          child: GestureDetector(
            key: ValueKey(start ? 'selectionStart' : 'selectionEnd'),
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => _grab(start: start, finger: d.globalPosition),
            onPanUpdate: (d) => _drag(d.globalPosition),
            onPanEnd: (_) => _release(),
            onPanCancel: _release,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(reach, 0, reach, reach),
              child: SizedBox.fromSize(
                size: size,
                child: materialTextSelectionControls.buildHandle(context, type, line),
              ),
            ),
          ),
        );
      }

      bool shows(double y) => y >= -1 && y <= height + 1;
      final t = AppLocalizations.of(context);
      final actions = [
        if (selection != null) ('copy', t.copy, widget.onCopy),
        if (widget.onPaste case final paste?) ('paste', t.paste, paste),
        ('selectAll', t.selectAll, widget.onSelectAll),
        if (widget.onOpenLink case final open?) ('openLink', t.openLink, open),
        if (widget.onAttach case final attach?) ('attach', t.attachFiles, attach),
        if (widget.onPassword case final password?) ('password', t.savedPasswords, password),
      ];
      return Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          if (selection != null) ...[
            if (shows(top.dy + line)) handle(TextSelectionHandleType.left, top + Offset(0, line), start: true),
            if (shows(bottom.dy)) handle(TextSelectionHandleType.right, bottom, start: false),
          ],
          if (_fixed == null)
            Positioned.fill(
              child: TextSelectionToolbar(
                anchorAbove: shift + Offset(middle, top.dy.clamp(0.0, height)),
                anchorBelow: shift + Offset(middle, (bottom.dy + 24).clamp(0.0, height - 60)),
                children: [
                  for (final (i, (id, label, run)) in actions.indexed)
                    TextSelectionToolbarTextButton(
                      key: ValueKey('touch-$id'),
                      padding: TextSelectionToolbarTextButton.getPadding(i, actions.length),
                      onPressed: run,
                      child: Text(label, style: Theme.of(context).textTheme.labelLarge),
                    ),
                ],
              ),
            ),
        ],
      );
    },
  );
}
