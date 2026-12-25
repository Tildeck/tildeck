import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:xterm/src/core/input/keys.dart';

/// What touching the terminal does besides scrolling, selecting, and opening
/// links. The keys go to [onKey], so that the app can add its modifiers.
class TerminalTouchGestures {
  const TerminalTouchGestures({
    this.dragSendsArrows = false,
    this.doubleTapSendsTab = false,
    this.twoFingersSendPages = false,
    this.arrowSpeed = 1,
    this.onThreeFingerTap,
    this.onKey,
    this.onZoomStart,
    this.onZoom,
    this.onSelected,
  });

  final bool dragSendsArrows;

  final bool doubleTapSendsTab;

  final bool twoFingersSendPages;

  /// How much faster than usual a held finger repeats the arrow keys.
  final double arrowSpeed;

  final void Function()? onThreeFingerTap;

  final void Function(TerminalKey key)? onKey;

  final void Function()? onZoomStart;

  /// The spread of the two fingers, 1 where the pinch began.
  final void Function(double scale)? onZoom;

  /// A long press ended without a drag.
  final void Function(Offset localPosition)? onSelected;
}

/// Turns a held finger's distance from where it was put down into arrow keys:
/// one at once, then more while it is held, faster the farther it is.
class ArrowDrag {
  ArrowDrag(this.onKey, {this.speed = 1});

  final void Function(TerminalKey key) onKey;

  final double speed;

  static const _deadZone = 14.0;

  TerminalKey? _direction;

  var _distance = 0.0;

  Timer? _timer;

  static Duration _period(double distance) => Duration(
      milliseconds: distance < 45
          ? 240
          : distance < 90
              ? 120
              : 45);

  static bool isDrag(Offset fromOrigin) => fromOrigin.distance >= _deadZone;

  void update(Offset fromOrigin) {
    _distance = fromOrigin.distance;
    if (!isDrag(fromOrigin)) return stop();
    final TerminalKey direction;
    if (fromOrigin.dx.abs() > fromOrigin.dy.abs()) {
      direction =
          fromOrigin.dx < 0 ? TerminalKey.arrowLeft : TerminalKey.arrowRight;
    } else {
      direction =
          fromOrigin.dy < 0 ? TerminalKey.arrowUp : TerminalKey.arrowDown;
    }
    if (direction == _direction) return;
    _direction = direction;
    _send();
  }

  void _send() {
    _timer?.cancel();
    final direction = _direction;
    if (direction == null) return;
    onKey(direction);
    _timer = Timer(_period(_distance) * (1 / speed), _send);
  }

  void stop() {
    _timer?.cancel();
    _direction = null;
  }
}

/// Tells a tap of three fingers, in place and lifted soon, from the drags that
/// begin the same way.
class ThreeFingerTap {
  static const _longest = Duration(milliseconds: 500);

  final _origins = <int, Offset>{};

  var _most = 0;

  var _moved = false;

  var _begun = Duration.zero;

  void down(PointerDownEvent event) {
    if (_origins.isEmpty) {
      _most = 0;
      _moved = false;
      _begun = event.timeStamp;
    }
    _origins[event.pointer] = event.position;
    if (_origins.length > _most) _most = _origins.length;
  }

  void move(PointerMoveEvent event) {
    final origin = _origins[event.pointer];
    if (origin == null) return;
    if ((event.position - origin).distance > kTouchSlop) _moved = true;
  }

  void cancel(PointerCancelEvent event) {
    if (_origins.remove(event.pointer) != null) _moved = true;
  }

  /// Whether lifting this finger ended such a tap.
  bool up(PointerUpEvent event) =>
      _origins.remove(event.pointer) != null &&
      _origins.isEmpty &&
      _most == 3 &&
      !_moved &&
      event.timeStamp - _begun < _longest;
}

/// Takes the gesture as soon as a second finger is down, before scrolling
/// does.
class TwoFingerGestureRecognizer extends ScaleGestureRecognizer {
  TwoFingerGestureRecognizer({super.debugOwner})
      : super(supportedDevices: {PointerDeviceKind.touch});

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (_pointers.length >= 2) resolve(GestureDisposition.accepted);
  }

  final _pointers = <int>{};

  @override
  void startTrackingPointer(int pointer, [Matrix4? transform]) {
    _pointers.add(pointer);
    super.startTrackingPointer(pointer, transform);
  }

  @override
  void stopTrackingPointer(int pointer) {
    _pointers.remove(pointer);
    super.stopTrackingPointer(pointer);
  }
}
