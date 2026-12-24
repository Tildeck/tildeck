import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/src/ui/gesture/touch_gestures.dart';

class TerminalGestureDetector extends StatelessWidget {
  const TerminalGestureDetector({
    super.key,
    this.child,
    this.onTapDown,
    this.onTapUp,
    this.onSecondaryTapDown,
    this.onSecondaryTapUp,
    this.onLongPressStart,
    this.onLongPressMoveUpdate,
    this.onLongPressEnd,
    this.onLongPressCancel,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
    this.onTwoFingerStart,
    this.onTwoFingerUpdate,
  });

  final Widget? child;

  final GestureTapDownCallback? onTapDown;

  final GestureTapUpCallback? onTapUp;

  final GestureTapDownCallback? onSecondaryTapDown;

  final GestureTapUpCallback? onSecondaryTapUp;

  final GestureLongPressStartCallback? onLongPressStart;

  final GestureLongPressMoveUpdateCallback? onLongPressMoveUpdate;

  final GestureLongPressEndCallback? onLongPressEnd;

  final GestureLongPressCancelCallback? onLongPressCancel;

  final GestureDragStartCallback? onDragStart;

  final GestureDragUpdateCallback? onDragUpdate;

  final GestureDragEndCallback? onDragEnd;

  final GestureDragCancelCallback? onDragCancel;

  final GestureScaleStartCallback? onTwoFingerStart;

  final GestureScaleUpdateCallback? onTwoFingerUpdate;

  @override
  Widget build(BuildContext context) {
    final gestures = <Type, GestureRecognizerFactory>{};

    gestures[TapGestureRecognizer] =
        GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
      () => TapGestureRecognizer(debugOwner: this),
      (TapGestureRecognizer instance) {
        instance
          ..onTapDown = onTapDown
          ..onTapUp = onTapUp
          ..onSecondaryTapDown = onSecondaryTapDown
          ..onSecondaryTapUp = onSecondaryTapUp;
      },
    );

    gestures[LongPressGestureRecognizer] =
        GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
      () => LongPressGestureRecognizer(
        debugOwner: this,
        supportedDevices: {PointerDeviceKind.touch},
      ),
      (LongPressGestureRecognizer instance) {
        instance
          ..onLongPressStart = onLongPressStart
          ..onLongPressMoveUpdate = onLongPressMoveUpdate
          ..onLongPressEnd = onLongPressEnd
          ..onLongPressCancel = onLongPressCancel;
      },
    );

    gestures[PanGestureRecognizer] =
        GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
      () => PanGestureRecognizer(
        debugOwner: this,
        supportedDevices: <PointerDeviceKind>{PointerDeviceKind.mouse},
      ),
      (PanGestureRecognizer instance) {
        instance
          ..dragStartBehavior = DragStartBehavior.down
          ..onStart = onDragStart
          ..onUpdate = onDragUpdate
          ..onEnd = onDragEnd
          ..onCancel = onDragCancel;
      },
    );

    gestures[TwoFingerGestureRecognizer] =
        GestureRecognizerFactoryWithHandlers<TwoFingerGestureRecognizer>(
      () => TwoFingerGestureRecognizer(debugOwner: this),
      (TwoFingerGestureRecognizer instance) {
        instance
          ..onStart = onTwoFingerStart
          ..onUpdate = onTwoFingerUpdate;
      },
    );

    return RawGestureDetector(
      gestures: gestures,
      excludeFromSemantics: true,
      child: child,
    );
  }
}
