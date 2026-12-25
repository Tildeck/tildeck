import 'dart:async';

class SilenceWatch {
  SilenceWatch({required Duration interval, required this.takeHeard, required this.ping, required this.close}) {
    _all.add(this);
    _timer = Timer.periodic(interval, (_) => _look());
    _ping();
  }

  final bool Function() takeHeard;
  final Future<void> Function() ping;
  final void Function() close;

  static final _all = <SilenceWatch>{};
  static const _silentIntervals = 3;

  late final Timer _timer;
  var _silent = 0;
  var _answersPings = false;
  var _checking = false;

  void _ping() => ping().then((_) => _answersPings = true).ignore();

  void _look() {
    if (_checking) return;
    _silent = takeHeard() || !_answersPings ? 0 : _silent + 1;
    _silent < _silentIntervals ? _ping() : close();
  }

  static Future<bool> closeSilent({required Duration within}) async {
    final closed = await Future.wait([for (final watch in _all.toList()) watch._closeIfSilent(within)]);
    return closed.contains(true);
  }

  Future<bool> _closeIfSilent(Duration within) async {
    if (!_answersPings || _checking) return false;
    _checking = true;
    takeHeard();
    _ping();
    await Future<void>.delayed(within);
    _checking = false;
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
