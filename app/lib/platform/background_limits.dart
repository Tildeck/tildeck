import 'package:flutter/services.dart';

import 'background_connections.dart';

abstract final class BackgroundLimits {
  static const _channel = MethodChannel('tildeck/background');

  static Future<bool> apply() async =>
      backgroundConnectionsSupported && (await _channel.invokeMethod<bool>('limitedInBackground') ?? false);

  static Future<void> openSettings() => _channel.invokeMethod<void>('openAppSettings');
}
