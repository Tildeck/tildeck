import 'dart:async';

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

  static const _passing = {
    ConnectProblem.disconnected,
    ConnectProblem.unreachable,
    ConnectProblem.timeout,
    ConnectProblem.serialFailed,
  };

  void connected() {
    _since = now();
    problem = null;
  }

  void lost(ConnectProblem? why) {
    if (_since case final since? when now().difference(since) >= steadyConnection) attempt = 0;
    _since = null;
    problem = why;
    if (!_passing.contains(why) || !allowed() || attempt >= reconnectDelays.length) return;
    waiting = reconnectDelays[attempt++].inSeconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      waiting = waiting! - 1;
      if (waiting! > 0) return changed();
      stop();
      again();
    });
  }

  void stop() {
    _timer?.cancel();
    waiting = null;
  }
}
