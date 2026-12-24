import 'dart:async';
import 'dart:collection';
import 'dart:math';

class Pace {
  Pace({int Function() now = _elapsed}) : _now = now, _tripSince = now();

  static int _elapsed() => _clock.elapsedMicroseconds;

  static final _clock = Stopwatch()..start();
  static final _shared = Expando<Pace>();

  static Pace of(Object connection) => _shared[connection] ??= Pace();

  static const most = 2 * 1024 * 1024;
  static const _fairShare = 128 * 1024;
  static const _nearlyNothing = 64 * 1024;
  static const _spare = 1.5;
  static const _speedHolds = Duration.microsecondsPerSecond;
  static const _tripHolds = 10 * Duration.microsecondsPerSecond;

  final int Function() _now;
  final _lanes = <PaceLane>{};
  int _limit = _fairShare;
  int _onTheWay = 0;
  int _arrived = 0;
  int? _trip;
  int _tripSince;
  int _speedSince = 0;
  double _speed = 0;
  double _speedBefore = 0;

  int get onTheWay => _onTheWay;

  void _next() {
    while (_onTheWay < _limit) {
      final waiting = _lanes.where((lane) => lane._waiting.isNotEmpty);
      if (waiting.isEmpty) return;
      final next = waiting.reduce((a, b) => b._onTheWay < a._onTheWay ? b : a);
      _lanes
        ..remove(next)
        ..add(next);
      final (length, turn) = next._waiting.removeFirst();
      next._onTheWay += length;
      _onTheWay += length;
      turn.complete((length: length, at: _now(), arrived: _arrived));
    }
  }

  void _ended(PaceTurn turn, {required bool answered}) {
    _onTheWay -= turn.length;
    if (answered) _measure(turn);
    _next();
  }

  void _measure(PaceTurn turn) {
    final now = _now();
    final took = max(1, now - turn.at);
    _arrived += turn.length;
    if (now - _speedSince > _speedHolds) {
      _speedSince = now;
      _speedBefore = _speed;
      _speed = 0;
    }
    _speed = max(_speed, (_arrived - turn.arrived) / took);
    if (now - _tripSince > _tripHolds) {
      _tripSince = now;
      _trip = null;
      _limit = _nearlyNothing;
    } else if (turn.at >= _tripSince) {
      final trip = _trip = min(_trip ?? took, took);
      _limit = (max(_speed, _speedBefore) * trip * _spare).round().clamp(_fairShare, most);
    }
  }
}

typedef PaceTurn = ({int length, int at, int arrived});

class PaceLane {
  PaceLane(this._pace) {
    _pace._lanes.add(this);
  }

  final Pace _pace;
  final _waiting = Queue<(int, Completer<PaceTurn>)>();
  int _onTheWay = 0;

  Future<PaceTurn> turn(int length) {
    final turn = Completer<PaceTurn>();
    _waiting.add((length, turn));
    _pace._next();
    return turn.future;
  }

  void ended(PaceTurn turn, {required bool answered}) {
    _onTheWay -= turn.length;
    _pace._ended(turn, answered: answered);
  }

  void close() {
    _waiting.clear();
    _pace._lanes.remove(this);
  }
}
