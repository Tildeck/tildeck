import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';

bool backgroundConnectionsSupported = Platform.isAndroid;

class BackgroundConnections {
  BackgroundConnections({bool? supported}) : _supported = supported ?? backgroundConnectionsSupported;

  static const _channel = MethodChannel('tildeck/background');

  final bool _supported;
  Map<String, String>? _shown;
  bool _askedForNotifications = false;

  set onDisconnectAll(VoidCallback? action) {
    if (!_supported) return;
    _channel.setMethodCallHandler(
      action == null
          ? null
          : (call) async {
              if (call.method == 'disconnectAll') action();
            },
    );
  }

  Future<void> askForNotifications() async {
    if (!_supported || _askedForNotifications) return;
    _askedForNotifications = true;
    await _channel.invokeMethod<bool>('askForNotifications');
  }

  Future<void> hide() async {
    if (_shown == null) return;
    _shown = null;
    await _channel.invokeMethod<bool>('hide');
  }

  Future<void> update(AppLocalizations t, {required List<String> sessions, required int forwards}) async {
    if (!_supported) return;
    final count = sessions.length + forwards;
    if (count == 0) return hide();
    final texts = {
      'channel': t.backgroundChannel,
      'title': t.backgroundConnections(count),
      'text': sessions.join(', '),
      'disconnect': t.disconnectAll,
    };
    if (mapEquals(_shown, texts)) return;
    _shown = texts;
    if (await _channel.invokeMethod<bool>('show', texts) != true) _shown = null;
  }
}
