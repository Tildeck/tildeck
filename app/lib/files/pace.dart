import 'dart:async';
import 'dart:collection';
import 'dart:math';

class Pace {
  Pace({int Function()? now}) : _now = now ?? (() => _clock.elapsedMicroseconds);

  static final _clock = Stopwatch()..start();
  static final _shared = Expando<Pace>();

  static Pace of(Object connection) => _shared[connection] ??= Pace();

  static const most = 2 * 1024 * 1024;
  static const _least = 64 * 1024;
  static const _wait = 75 * Duration.microsecondsPerMillisecond;
  static const _remembered = Duration.microsecondsPerSecond;

  final int Function() _now;
  final _lanes = <PaceLane>{};
  int _limit = 2 * _least;
  int _onTheWay = 0;
  int _arrived = 0;
  int _quickest = Duration.microsecondsPerHour;
  int _since = 0;
  double _speed = 0;
  double _speedBefore = 0;

  int get onTheWay => _onTheWay;

  Future<T> timed<T>(Future<T> Function() request) async {
    final sentAt = _now();
    final answer = await request();
    _quickest = min(_quickest, _now() - sentAt);
    return answer;
  }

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
    final full = _onTheWay >= _limit;
    _onTheWay -= turn.length;
    if (answered) _measure(turn, full: full);
    _next();
  }

  void _measure(PaceTurn turn, {required bool full}) {
    final now = _now();
    final took = max(1, now - turn.at);
    _arrived += turn.length;
    _quickest = min(_quickest, took);
    if (now - _since > _remembered) {
      _since = now;
      _speedBefore = _speed;
      _speed = 0;
    }
    _speed = max(_speed, (_arrived - turn.arrived) / took);
    final mayTake = _quickest + _wait;
    final queued = took > _quickest + _wait ~/ 2;
    final wanted = queued ? (max(_speed, _speedBefore) * mayTake).round() : _limit + (full ? turn.length : 0);
    _limit = wanted.clamp(_least, most);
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
