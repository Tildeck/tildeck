import 'dart:math' show max;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/core.dart';
import 'package:xterm/src/ui/infinite_scroll_view.dart';

/// Handles scrolling gestures in the alternate screen buffer. In alternate
/// screen buffer, the terminal don't have a scrollback buffer, instead, the
/// scroll gestures are converted to escape sequences based on the current
/// report mode declared by the application.
class TerminalScrollGestureHandler extends StatefulWidget {
  const TerminalScrollGestureHandler({
    super.key,
    required this.terminal,
    required this.getCellOffset,
    required this.getLineHeight,
    this.simulateScroll = true,
    required this.child,
  });

  final Terminal terminal;

  /// Returns the cell offset for the pixel offset.
  final CellOffset Function(Offset) getCellOffset;

  /// Returns the pixel height of lines in the terminal.
  final double Function() getLineHeight;

  /// Whether to simulate scroll events in the terminal when the application
  /// doesn't declare it supports mouse wheel events. true by default as it
  /// is the default behavior of most terminals.
  final bool simulateScroll;

  final Widget child;

  @override
  State<TerminalScrollGestureHandler> createState() =>
      _TerminalScrollGestureHandlerState();
}

class _TerminalScrollGestureHandlerState
    extends State<TerminalScrollGestureHandler> {
  /// Whether the application is in alternate screen buffer. If false, then this
  /// widget does nothing.
  var isAltBuffer = false;

  /// The offset of the last scroll event, and what of it was not sent yet.
  var lastOffset = 0.0;

  var unsentOffset = 0.0;

  /// This variable tracks the last offset where the scroll gesture started.
  /// Used to calculate the cell offset of the terminal mouse event.
  var lastPointerPosition = Offset.zero;

  @override
  void initState() {
    widget.terminal.addListener(_onTerminalUpdated);
    isAltBuffer = widget.terminal.isUsingAltBuffer;
    super.initState();
  }

  @override
  void dispose() {
    widget.terminal.removeListener(_onTerminalUpdated);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TerminalScrollGestureHandler oldWidget) {
    if (oldWidget.terminal != widget.terminal) {
      oldWidget.terminal.removeListener(_onTerminalUpdated);
      widget.terminal.addListener(_onTerminalUpdated);
      isAltBuffer = widget.terminal.isUsingAltBuffer;
    }
    super.didUpdateWidget(oldWidget);
  }

  void _onTerminalUpdated() {
    if (isAltBuffer != widget.terminal.isUsingAltBuffer) {
      isAltBuffer = widget.terminal.isUsingAltBuffer;
      lastOffset = 0;
      unsentOffset = 0;
      setState(() {});
    }
  }

  void _onScroll(double offset) {
    unsentOffset += offset - lastOffset;
    lastOffset = offset;

    final linesPerEvent =
        widget.terminal.mouseMode.reportScroll ? _wheelLines : 1;
    final step = widget.getLineHeight() * linesPerEvent;

    while (unsentOffset.abs() >= step) {
      final up = unsentOffset < 0;
      unsentOffset += up ? step : -step;
      _sendScroll(
        widget.terminal,
        widget.getCellOffset(lastPointerPosition),
        up: up,
        simulate: widget.simulateScroll,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isAltBuffer) {
      return widget.child;
    }

    return Listener(
      onPointerDown: (event) => lastPointerPosition = event.localPosition,
      onPointerPanZoomStart: (event) =>
          lastPointerPosition = event.localPosition,
      child: InfiniteScrollView(
        onScroll: _onScroll,
        child: widget.child,
      ),
    );
  }
}

const _wheelLines = 3;

/// Sends one step of the wheel to the program, or one arrow key to a program
/// that does not take the mouse.
void _sendScroll(
  Terminal terminal,
  CellOffset cell, {
  required bool up,
  required bool simulate,
}) {
  final handled = terminal.mouseInput(
    up ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
    TerminalMouseButtonState.down,
    CellOffset(cell.x, max(0, cell.y - terminal.buffer.scrollBack)),
  );
  if (!handled && simulate) {
    terminal.keyInput(up ? TerminalKey.arrowUp : TerminalKey.arrowDown);
  }
}

/// The mouse wheel over the terminal: to the program on the alternate screen,
/// to [onZoom] with Ctrl held, and otherwise left to the scrollback. It sits
/// inside the scrollback's [Scrollable] to be asked first.
class TerminalWheelHandler extends StatefulWidget {
  const TerminalWheelHandler({
    super.key,
    required this.terminal,
    required this.getCellOffset,
    required this.simulateScroll,
    required this.child,
    this.onZoom,
  });

  final Terminal terminal;

  final CellOffset Function(Offset) getCellOffset;

  final bool simulateScroll;

  /// Told 1 or -1.
  final void Function(int direction)? onZoom;

  final Widget child;

  @override
  State<TerminalWheelHandler> createState() => _TerminalWheelHandlerState();
}

class _TerminalWheelHandlerState extends State<TerminalWheelHandler> {
  static const _notch = 100.0;

  var _remainder = 0.0;

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    final keyboard = HardwareKeyboard.instance;
    final zooms = keyboard.isControlPressed && widget.onZoom != null;
    if (!zooms && !widget.terminal.isUsingAltBuffer) return;
    final shift = keyboard.isShiftPressed;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final delta = event.scrollDelta.dy;
      if (zooms) return widget.onZoom!(delta < 0 ? 1 : -1);
      if (!shift) _turn(delta, event.localPosition);
    });
  }

  void _turn(double delta, Offset position) {
    if (delta.sign != _remainder.sign) _remainder = 0;
    _remainder += delta;
    if (_remainder.abs() < _notch / 2) return;
    final notches = max(1, (_remainder.abs() / _notch).round());
    _remainder = 0;
    final count = widget.terminal.mouseMode.reportScroll
        ? notches
        : notches * _wheelLines;
    for (var i = 0; i < count; i++) {
      _sendScroll(
        widget.terminal,
        widget.getCellOffset(position),
        up: delta < 0,
        simulate: widget.simulateScroll,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(onPointerSignal: _onPointerSignal, child: widget.child);
  }
}
