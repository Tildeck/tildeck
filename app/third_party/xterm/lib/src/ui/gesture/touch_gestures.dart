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
    this.onKey,
    this.onZoomStart,
    this.onZoom,
    this.onSelected,
  });

  final bool dragSendsArrows;

  final bool doubleTapSendsTab;

  final bool twoFingersSendPages;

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
  ArrowDrag(this.onKey);

  final void Function(TerminalKey key) onKey;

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

  void update(Offset fromOrigin) {
    _distance = fromOrigin.distance;
    if (_distance < _deadZone) return stop();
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
    _timer = Timer(_period(_distance), _send);
  }

  void stop() {
    _timer?.cancel();
    _direction = null;
  }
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
