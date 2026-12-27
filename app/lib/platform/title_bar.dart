import 'dart:typed_data';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

const _channel = MethodChannel('tildeck/window');

Future<void> setTitleBarDark(bool dark) async {
  if (defaultTargetPlatform == TargetPlatform.windows) await _channel.invokeMethod<void>('setDark', dark);
}

enum MaximizeButtonState { idle, hovered, pressed }

abstract final class WindowControls {
  static void listen({
    required void Function(bool maximized) onMaximized,
    required void Function(MaximizeButtonState state) onMaximizeButton,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'maximized':
          onMaximized(call.arguments as bool);
        case 'maximizeButton':
          onMaximizeButton(MaximizeButtonState.values[call.arguments as int]);
      }
    });
    _send('reportMaximized');
  }

  static void stopListening() => _channel.setMethodCallHandler(null);

  static void minimize() => _send('minimize');
  static void toggleMaximized() => _send('toggleMaximized');
  static void close() => _send('close');
  static void startDrag() => _send('startDrag');
  static void showSystemMenu() => _send('showSystemMenu');

  static void placeMaximizeButton(Rect physical) => _send(
    'placeMaximizeButton',
    Int32List.fromList([physical.left.round(), physical.top.round(), physical.right.round(), physical.bottom.round()]),
  );

  static void _send(String method, [Object? arguments]) => _channel.invokeMethod<void>(method, arguments).ignore();
}
