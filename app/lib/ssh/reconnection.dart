import 'dart:async';
import 'dart:math';

import '../terminal/terminal_options.dart' show reconnectDelays, steadyConnection;
import 'ssh_connector.dart' show ConnectProblem;

class Reconnection {
  Reconnection({required this.allowed, required this.again, required this.changed, this.now = DateTime.now});

  final bool Function() allowed;
  final void Function() again;
  final void Function() changed;
  final DateTime Function() now;

  int attempt = 0;
  int? waiting;
  ConnectProblem? problem;
  ConnectProblem? get failure => problem == ConnectProblem.disconnected ? null : problem;

  Timer? _timer;
  DateTime? _since;

  static final _waiting = <Reconnection>{};

  static int get drops => _drops;
  static var _drops = 0;

  static const _passing = {
    ConnectProblem.disconnected,
    ConnectProblem.unreachable,
    ConnectProblem.timeout,
    ConnectProblem.serialFailed,
    ConnectProblem.relayOffline,
    ConnectProblem.relayUnsupported,
    ConnectProblem.relayServerFailing,
    ConnectProblem.relayFull,
    ConnectProblem.relayRateLimited,
  };
  static const computerSlept = Duration(seconds: 10);

  static void tryAllNow() {
    for (final reconnection in _waiting.toList()) {
      reconnection._tryNow();
    }
  }

  void connected() {
    _since = now();
    problem = null;
  }

  void lost(ConnectProblem? why, {bool repeatable = true}) {
    if (_since case final since? when now().difference(since) >= steadyConnection) attempt = 0;
    _since = null;
    problem = why;
    if (why == ConnectProblem.disconnected) _drops++;
    if (!_passing.contains(why) || !repeatable || !allowed()) return;
    waiting = reconnectDelays[min(attempt++, reconnectDelays.length - 1)].inSeconds;
    _waiting.add(this);
    var last = now();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final slept = now().difference(last) >= computerSlept;
      last = now();
      if (slept) return _tryNow();
      waiting = waiting! - 1;
      waiting! > 0 ? changed() : _again();
    });
  }

  void _tryNow() {
    attempt = 1;
    _again();
  }

  void _again() {
    stop();
    again();
  }

  void stop() {
    _timer?.cancel();
    waiting = null;
    _waiting.remove(this);
  }
}
