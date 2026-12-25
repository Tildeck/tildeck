import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

const _channel = MethodChannel('tildeck/window');

Future<void> setTitleBarDark(bool dark) async {
  if (defaultTargetPlatform == TargetPlatform.windows) await _channel.invokeMethod<void>('setDark', dark);
}
