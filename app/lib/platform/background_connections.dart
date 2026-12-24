import 'dart:io';

import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';

bool backgroundConnectionsSupported = Platform.isAndroid;

/// Keeps open connections alive while another app is in front (Android),
/// with a notification that names how many there are. Elsewhere it does
/// nothing: a desktop app keeps running.
class BackgroundConnections {
  BackgroundConnections({bool? supported}) : _supported = supported ?? backgroundConnectionsSupported;

  static const _channel = MethodChannel('tildeck/background');

  final bool _supported;
  Map<String, String>? _shown;

  /// Called when the user disconnects everything from the notification.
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

  /// Asks to show notifications, once per start, when a connection works:
  /// not over the questions asked while connecting.
  Future<void> askForNotifications() async {
    if (_supported) await _channel.invokeMethod<bool>('askForNotifications');
  }

  Future<void> update(AppLocalizations t, {required List<String> sessions, required int forwards}) async {
    if (!_supported) return;
    final count = sessions.length + forwards;
    if (count == 0) {
      if (_shown == null) return;
      _shown = null;
      await _channel.invokeMethod<bool>('hide');
      return;
    }
    final texts = {
      'channel': t.backgroundChannel,
      'title': t.backgroundConnections(count),
      'text': sessions.join(', '),
      'disconnect': t.disconnectAll,
    };
    if (_shown case final shown?
        when shown.length == texts.length && texts.entries.every((e) => shown[e.key] == e.value)) {
      return;
    }
    _shown = texts;
    if (await _channel.invokeMethod<bool>('show', texts) != true) _shown = null;
  }
}
