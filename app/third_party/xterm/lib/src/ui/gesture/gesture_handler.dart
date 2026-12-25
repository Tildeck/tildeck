import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/src/core/buffer/cell_offset.dart';
import 'package:xterm/src/core/buffer/line.dart';
import 'package:xterm/src/core/input/keys.dart';
import 'package:xterm/src/core/mouse/button.dart';
import 'package:xterm/src/core/mouse/button_state.dart';
import 'package:xterm/src/core/mouse/mode.dart';
import 'package:xterm/src/terminal_view.dart';
import 'package:xterm/src/ui/controller.dart';
import 'package:xterm/src/ui/gesture/gesture_detector.dart';
import 'package:xterm/src/ui/gesture/touch_gestures.dart';
import 'package:xterm/src/ui/pointer_input.dart';
import 'package:xterm/src/ui/render.dart';

class TerminalGestureHandler extends StatefulWidget {
  const TerminalGestureHandler({
    super.key,
    required this.terminalView,
    required this.terminalController,
    this.child,
    this.onTapUp,
    this.onSecondaryTapDown,
    this.onSecondaryTapUp,
    this.isLink,
    this.onLinkOpen,
    this.touch = const TerminalTouchGestures(),
    this.readOnly = false,
  });

  final TerminalViewState terminalView;

  final TerminalController terminalController;

  final Widget? child;

  final GestureTapUpCallback? onTapUp;

  final GestureTapDownCallback? onSecondaryTapDown;

  final GestureTapUpCallback? onSecondaryTapUp;

  final bool Function(CellOffset cell)? isLink;

  final void Function(CellOffset cell)? onLinkOpen;

  final TerminalTouchGestures touch;

  final bool readOnly;

  @override
  State<TerminalGestureHandler> createState() => _TerminalGestureHandlerState();
}

enum _TwoFingers { undecided, zoom, pages }

class _TerminalGestureHandlerState extends State<TerminalGestureHandler> {
  TerminalViewState get terminalView => widget.terminalView;

  RenderTerminal get renderTerminal => terminalView.renderTerminal;

  /// The mouse press went to the program or to a link, not to the terminal.
  var _pressTaken = false;

  int? _programPointer;

  var _programButton = TerminalMouseButton.left;

  CellOffset? _reportedCell;

  int? _linkPointer;

  var _taps = 0;

  Offset? _lastTap;

  Timer? _tapsTimer;

  Offset? _longPressOrigin;

  ArrowDrag? _arrows;

  final _threeFingers = ThreeFingerTap();

  CellAnchor? _dragBase;

  Offset? _dragPosition;

  Timer? _dragScroll;

  var _twoFingers = _TwoFingers.undecided;

  var _twoFingersTravel = 0.0;

  static const _pageTravel = 60.0;

  @override
  void dispose() {
    _tapsTimer?.cancel();
    _arrows?.stop();
    _dragScroll?.cancel();
    _dragBase?.dispose();
    super.dispose();
  }

  bool get _programTakesMouse =>
      !widget.readOnly &&
      terminalView.widget.terminal.mouseMode != MouseMode.none &&
      widget.terminalController.shouldSendPointerInput(PointerInput.tap);

  bool _report(
    TerminalMouseButton button,
    TerminalMouseButtonState state,
    Offset position, {
    bool motion = false,
  }) {
    final keyboard = HardwareKeyboard.instance;
    return renderTerminal.mouseEvent(
      button,
      state,
      position,
      motion: motion,
      modifiers: (keyboard.isAltPressed ? 8 : 0) +
          (keyboard.isControlPressed ? 16 : 0),
    );
  }

  bool _isLink(Offset position) =>
      widget.isLink?.call(renderTerminal.getCellOffset(position)) ?? false;

  void _onPointerDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse) {
      _pressTaken = false;
      _threeFingers.down(event);
      return;
    }
    if (_programPointer != null) return;
    _pressTaken = false;
    final keyboard = HardwareKeyboard.instance;
    if (event.buttons == kPrimaryMouseButton &&
        (keyboard.isControlPressed || keyboard.isMetaPressed) &&
        _isLink(event.localPosition)) {
      _pressTaken = true;
      _linkPointer = event.pointer;
      return;
    }
    if (!_programTakesMouse || keyboard.isShiftPressed) return;
    final button = switch (event.buttons) {
      kSecondaryMouseButton => TerminalMouseButton.right,
      kMiddleMouseButton => TerminalMouseButton.middle,
      _ => TerminalMouseButton.left,
    };
    if (_report(button, TerminalMouseButtonState.down, event.localPosition)) {
      _pressTaken = true;
      _programPointer = event.pointer;
      _programButton = button;
      _reportedCell = renderTerminal.getCellOffset(event.localPosition);
    }
  }

  void _reportMotion(TerminalMouseButton button, Offset position) {
    final cell = renderTerminal.getCellOffset(position);
    if (cell == _reportedCell) return;
    _reportedCell = cell;
    _report(button, TerminalMouseButtonState.down, position, motion: true);
  }

  void _onPointerMove(PointerMoveEvent event) {
    _threeFingers.move(event);
    if (event.pointer != _programPointer) return;
    _reportMotion(_programButton, event.localPosition);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_threeFingers.up(event)) widget.touch.onThreeFingerTap?.call();
    if (event.pointer == _programPointer) {
      _programPointer = null;
      _report(
          _programButton, TerminalMouseButtonState.up, event.localPosition);
    }
    if (event.pointer == _linkPointer) {
      _linkPointer = null;
      if (_isLink(event.localPosition)) {
        widget.onLinkOpen
            ?.call(renderTerminal.getCellOffset(event.localPosition));
      }
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _threeFingers.cancel(event);
    if (event.pointer == _programPointer) {
      _programPointer = null;
      _report(
          _programButton, TerminalMouseButtonState.up, event.localPosition);
    }
    if (event.pointer == _linkPointer) _linkPointer = null;
  }

  void _onPointerHover(PointerHoverEvent event) {
    if (event.kind != PointerDeviceKind.mouse ||
        !_programTakesMouse ||
        terminalView.widget.terminal.mouseMode != MouseMode.upDownScrollMove ||
        HardwareKeyboard.instance.isShiftPressed) {
      return;
    }
    _reportMotion(TerminalMouseButton.none, event.localPosition);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      onPointerHover: _onPointerHover,
      child: TerminalGestureDetector(
        onTapDown: _onTapDown,
        onTapUp: _onTapUp,
        onSecondaryTapDown: (details) {
          if (!_pressTaken) widget.onSecondaryTapDown?.call(details);
        },
        onSecondaryTapUp: (details) {
          if (!_pressTaken) widget.onSecondaryTapUp?.call(details);
        },
        onLongPressStart: _onLongPressStart,
        onLongPressMoveUpdate: _onLongPressMoveUpdate,
        onLongPressEnd: _onLongPressEnd,
        onLongPressCancel: _stopArrows,
        onDragStart: _onDragStart,
        onDragUpdate: _onDragUpdate,
        onDragEnd: (_) => _endDrag(),
        onDragCancel: _endDrag,
        onTwoFingerStart: _onTwoFingerStart,
        onTwoFingerUpdate: _onTwoFingerUpdate,
        child: widget.child,
      ),
    );
  }

  void _countTap(Offset position) {
    final last = _lastTap;
    final near = last != null && (position - last).distance <= kDoubleTapSlop;
    _taps = _tapsTimer != null && near ? _taps + 1 : 1;
    _lastTap = position;
    _tapsTimer?.cancel();
    _tapsTimer = Timer(kDoubleTapTimeout, () => _tapsTimer = null);
  }

  void _onTapDown(TapDownDetails details) {
    if (details.kind == PointerDeviceKind.touch) return;
    _countTap(details.globalPosition);
    terminalView.focusOrClearSelection();
    if (_pressTaken) return;
    if (_taps == 2) renderTerminal.selectWord(details.localPosition);
    if (_taps == 3) renderTerminal.selectLine(details.localPosition);
  }

  void _onTapUp(TapUpDetails details) {
    if (details.kind != PointerDeviceKind.touch) {
      if (!_pressTaken) widget.onTapUp?.call(details);
      return;
    }
    final position = details.localPosition;
    _countTap(details.globalPosition);
    if (_taps == 2 && widget.touch.doubleTapSendsTab) {
      _taps = 0;
      widget.touch.onKey?.call(TerminalKey.tab);
      return;
    }
    if (_taps == 2) return renderTerminal.selectWord(position);
    final selected = widget.terminalController.selection != null;
    if (!selected && _programTakesMouse) {
      _report(
          TerminalMouseButton.left, TerminalMouseButtonState.down, position);
      _report(TerminalMouseButton.left, TerminalMouseButtonState.up, position);
    } else if (!selected && _isLink(position)) {
      widget.onLinkOpen?.call(renderTerminal.getCellOffset(position));
      return;
    }
    terminalView.focusOrClearSelection();
    widget.onTapUp?.call(details);
  }

  void _onLongPressStart(LongPressStartDetails details) {
    _longPressOrigin = details.localPosition;
    Feedback.forLongPress(context);
    widget.terminalController.clearSelection();
    renderTerminal.selectWord(details.localPosition);
  }

  void _onLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    final origin = _longPressOrigin;
    if (origin == null) return;
    if (!widget.touch.dragSendsArrows) {
      renderTerminal.selectWord(origin, details.localPosition);
      return;
    }
    if (_arrows == null) {
      if (details.localOffsetFromOrigin.distance < kTouchSlop) return;
      widget.terminalController.clearSelection();
      _arrows = ArrowDrag((key) => widget.touch.onKey?.call(key),
          speed: widget.touch.arrowSpeed);
    }
    _arrows!.update(details.localOffsetFromOrigin);
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    if (_arrows != null) return _stopArrows();
    widget.touch.onSelected?.call(details.localPosition);
  }

  void _stopArrows() {
    _arrows?.stop();
    _arrows = null;
  }

  void _onDragStart(DragStartDetails details) {
    if (_pressTaken) return;
    _dragBase?.dispose();
    final cell = renderTerminal.getCellOffset(details.localPosition);
    _dragBase =
        terminalView.widget.terminal.buffer.createAnchorFromOffset(cell);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_dragBase == null) return;
    _dragPosition = details.localPosition;
    _extendDrag();
    final outside = _outside(details.localPosition.dy);
    if (outside == 0) {
      _dragScroll?.cancel();
      _dragScroll = null;
    } else {
      _dragScroll ??=
          Timer.periodic(const Duration(milliseconds: 50), (_) => _scrollDrag());
    }
  }

  double _outside(double y) {
    if (y < 0) return y;
    final height = renderTerminal.size.height;
    return y > height ? y - height : 0;
  }

  void _scrollDrag() {
    final position = _dragPosition;
    if (position == null) return;
    terminalView.scrollBy(_outside(position.dy).clamp(-80.0, 80.0));
    _extendDrag();
  }

  void _extendDrag() {
    final base = _dragBase;
    if (base == null || !base.attached) return;
    renderTerminal.selectBetween(
        base.offset, renderTerminal.getCellOffset(_dragPosition!));
  }

  void _endDrag() {
    _dragScroll?.cancel();
    _dragScroll = null;
    _dragBase?.dispose();
    _dragBase = null;
  }

  void _onTwoFingerStart(ScaleStartDetails details) {
    _twoFingers = _TwoFingers.undecided;
    _twoFingersTravel = 0;
  }

  void _onTwoFingerUpdate(ScaleUpdateDetails details) {
    if (details.pointerCount != 2) return;
    _twoFingersTravel += details.focalPointDelta.dy;
    if (_twoFingers == _TwoFingers.undecided) {
      if ((details.scale - 1).abs() > 0.08) {
        _twoFingers = _TwoFingers.zoom;
        widget.touch.onZoomStart?.call();
      } else if (_twoFingersTravel.abs() > kTouchSlop) {
        _twoFingers = _TwoFingers.pages;
      }
    }
    if (_twoFingers == _TwoFingers.zoom) {
      widget.touch.onZoom?.call(details.scale);
    }
    if (_twoFingers == _TwoFingers.pages && widget.touch.twoFingersSendPages) {
      while (_twoFingersTravel.abs() >= _pageTravel) {
        final up = _twoFingersTravel > 0;
        _twoFingersTravel -= up ? _pageTravel : -_pageTravel;
        widget.touch.onKey?.call(up ? TerminalKey.pageUp : TerminalKey.pageDown);
      }
    }
  }
}
