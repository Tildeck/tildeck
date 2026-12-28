import 'dart:async';

import 'package:flutter/foundation.dart';

class SilenceWatch {
  SilenceWatch({required Duration interval, required this.takeHeard, required this.ping, required this.close}) {
    _all.add(this);
    _timer = Timer.periodic(interval, (_) => _look());
    _ping();
  }

  final bool Function() takeHeard;
  final Future<void> Function() ping;
  final void Function() close;

  final latency = ValueNotifier<Duration?>(null);

  static final _all = <SilenceWatch>{};
  static const _silentIntervals = 3;

  late final Timer _timer;
  var _silent = 0;
  var _answersPings = false;
  Future<bool>? _check;

  void _ping() {
    final sinceAsked = Stopwatch()..start();
    ping().then((_) {
      _answersPings = true;
      latency.value = sinceAsked.elapsed;
    }).ignore();
  }

  void _look() {
    if (_check != null) return;
    _silent = takeHeard() || !_answersPings ? 0 : _silent + 1;
    _silent < _silentIntervals ? _ping() : close();
  }

  static Future<bool> closeSilent({required Duration within}) async {
    final closed = await Future.wait([for (final watch in _all.toList()) watch._closeIfSilent(within)]);
    return closed.contains(true);
  }

  Future<bool> _closeIfSilent(Duration within) async =>
      _answersPings && await (_check ??= _hearsNothing(within).whenComplete(() => _check = null));

  Future<bool> _hearsNothing(Duration within) async {
    takeHeard();
    _ping();
    await Future<void>.delayed(within);
    if (!_all.contains(this)) return false;
    _silent = 0;
    if (takeHeard()) return false;
    close();
    return true;
  }

  void stop() {
    _timer.cancel();
    _all.remove(this);
  }
}
