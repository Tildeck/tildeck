import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';

import '../ssh/reconnection.dart';
import '../ssh/silence_watch.dart';

class NetworkReturn {
  NetworkReturn({Future<Set<String>> Function()? addresses}) : _addresses = addresses ?? _ownAddresses;

  static const channel = MethodChannel('tildeck/network');

  final Future<Set<String>> Function() _addresses;
  static const _answerWait = Duration(seconds: 5);
  static const _networkBackAfterSleep = Duration(seconds: 10);

  Timer? _timer;
  late DateTime _lookedAt;
  Set<String>? _last;

  void listen() {
    if (Platform.isAndroid) {
      channel.setMethodCallHandler((call) async {
        if (call.method != 'available') return;
        Reconnection.tryAllNow();
        SilenceWatch.closeSilent(within: _answerWait).ignore();
      });
    } else {
      watchAddresses();
    }
  }

  void watchAddresses() {
    _lookedAt = clock.now();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _look());
  }

  Future<void> _look() async {
    final now = clock.now();
    final slept = now.difference(_lookedAt) >= Reconnection.computerSlept;
    _lookedAt = now;
    if (slept) SilenceWatch.closeSilent(within: _networkBackAfterSleep).ignore();
    if (!Reconnection.anyWaiting) {
      _last = null;
      return;
    }
    final Set<String> found;
    try {
      found = await _addresses();
    } on SocketException {
      return;
    }
    final last = _last;
    _last = found;
    if (last != null && found.difference(last).isNotEmpty) Reconnection.tryAllNow();
  }

  static Future<Set<String>> _ownAddresses() async => {
    for (final interface in await NetworkInterface.list())
      for (final address in interface.addresses) address.address,
  };

  void dispose() {
    _timer?.cancel();
    if (Platform.isAndroid) channel.setMethodCallHandler(null);
  }
}
