import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../ssh/reconnection.dart';

class NetworkReturn {
  NetworkReturn({Future<Set<String>> Function()? addresses}) : _addresses = addresses ?? _ownAddresses;

  static const channel = MethodChannel('tildeck/network');

  final Future<Set<String>> Function() _addresses;
  Timer? _timer;
  Set<String>? _last;

  void listen() {
    if (Platform.isAndroid) {
      channel.setMethodCallHandler((call) async {
        if (call.method == 'available') Reconnection.tryAllNow();
      });
    } else {
      watchAddresses();
    }
  }

  void watchAddresses() => _timer = Timer.periodic(const Duration(seconds: 3), (_) => _look());

  Future<void> _look() async {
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
