import 'dart:io' show Platform;

import 'package:flutter/services.dart';

bool hostShortcutsSupported = Platform.isAndroid;

abstract final class HostShortcuts {
  static const _channel = MethodChannel('tildeck/shortcuts');

  static Future<bool> available() async => await _channel.invokeMethod<bool>('available') ?? false;

  static Future<bool> pin({required String hostId, required String name}) async {
    try {
      return await _channel.invokeMethod<bool>('pin', {'host': hostId, 'name': name}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> takeOpened() => _channel.invokeMethod<String>('takeOpened');
}
