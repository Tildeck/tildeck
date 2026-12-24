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

  final _known = <Object>{};
  String? _waiting;

  void listen({required VoidCallback onDisconnectAll, required void Function({required bool waiting}) onOpen}) {
    if (!_supported) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'disconnectAll':
          onDisconnectAll();
        case 'open':
          onOpen(waiting: call.arguments == 'waiting');
      }
    });
  }

  void stopListening() {
    if (_supported) _channel.setMethodCallHandler(null);
  }

  Future<void> askForNotifications() async {
    if (!_supported || _askedForNotifications) return;
    _askedForNotifications = true;
    await _channel.invokeMethod<bool>('askForNotifications');
  }

  Future<void> hide() async {
    if (_shown == null) return;
    _shown = null;
    _waiting = null;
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

  Future<void> tellWaiting(AppLocalizations t, Map<Object, String> sessions, {required bool inFront}) async {
    if (!_supported) return;
    if (inFront) {
      _known
        ..clear()
        ..addAll(sessions.keys);
    } else {
      _known.retainAll(sessions.keys);
    }
    final names = [
      for (final MapEntry(key: session, value: name) in sessions.entries)
        if (!_known.contains(session)) name,
    ].join(', ');
    if (names == (_waiting ?? '')) return;
    if (names.isEmpty) {
      _waiting = null;
      return _channel.invokeMethod<void>('stopWaiting');
    }
    _waiting = names;
    await _channel.invokeMethod<void>('waiting', {
      'channel': t.waitingChannel,
      'title': t.waitingForAnswer,
      'text': names,
    });
  }
}
