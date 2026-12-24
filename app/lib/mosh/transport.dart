import 'dart:math';
import 'dart:typed_data';

import 'ocb.dart';
import 'wire.dart';

typedef HostState = ({int oldNum, int newNum, List<int> kept, HostChange change});

class _Sent {
  _Sent(this.num, this.end, this.at) : firstAt = at;
  final int num;
  final int end;
  final int firstAt;
  int at;
}

class MoshTransport {
  MoshTransport(Uint8List key, {required int now, required this.onState})
    : _ocb = AesOcb(key),
      _lastHeard = now,
      _lastSent = now,
      _sent = [_Sent(0, 0, now - 1000)];

  final void Function(HostState state) onState;
  final AesOcb _ocb;
  final _fragments = Fragments();

  static const heartbeat = 3000;

  static const _ackDelay = 100;

  static const _collect = 8;
  static const _quietAfter = 10000;
  static const _stateBytes = 8 * 1024;
  static const _windowBytes = 64 * 1024;
  static const _maxStates = 32;
  static const _shutdownTries = 10;

  final _events = <UserEvent>[];
  int _firstEvent = 0;
  int get _end => _firstEvent + _events.length;

  final List<_Sent> _sent;
  int? _pendingSince;

  final _received = <int>[0];
  int _newestReceived = 0;

  int _sequence = 0;
  int _expectedSequence = 0;
  ({int timestamp, int at})? _toAnswer;

  double? _smoothedRtt;
  double _rttVariation = 0;

  int _lastSent;
  int? _ackBy;
  bool _sendNow = false;
  int? _closingSince;
  int _shutdownsSent = 0;

  int _lastHeard;

  bool heard = false;

  bool serverClosed = false;

  bool closeAcknowledged = false;

  bool incompatible = false;

  double? get rtt => _smoothedRtt;

  int unansweredFor(int now) => _sent.length > 1 ? now - _sent[1].firstAt : 0;

  int get _retransmitAfter => _smoothedRtt == null ? 1000 : (_smoothedRtt! + 4 * _rttVariation).ceil().clamp(50, 1000);

  int get _sendInterval => _smoothedRtt == null ? 250 : (_smoothedRtt! / 2).ceil().clamp(20, 250);

  int get nextStateNum => _sent.last.num + 1;

  static int _size(UserEvent event) => event is KeysEvent ? event.keys.length : 8;

  void add(UserEvent event, int now) {
    if (_closingSince != null || serverClosed) return;
    if (event case KeysEvent(:final keys) when keys.length > 1024) {
      for (var i = 0; i < keys.length; i += 1024) {
        _events.add(KeysEvent(Uint8List.sublistView(keys, i, min(keys.length, i + 1024))));
      }
    } else {
      _events.add(event);
    }
    _pendingSince ??= now;
  }

  void announce() => _sendNow = true;

  void close(int now) => _closingSince ??= now;

  bool get gaveUpClosing => _shutdownsSent >= _shutdownTries;

  _Sent _likely(int now) {
    var likely = _sent.first;
    for (final state in _sent.skip(1)) {
      if (now - state.at >= _retransmitAfter + _ackDelay) break;
      likely = state;
    }
    return likely;
  }

  Iterable<UserEvent> _between(int from, int to) => _events.getRange(from - _firstEvent, to - _firstEvent);

  static int _bytes(Iterable<UserEvent> events) => events.fold(0, (sum, e) => sum + _size(e));

  int get nextAt {
    if (_sendNow) return _lastSent;
    if (serverClosed && _ackBy == null) return _lastSent + heartbeat;
    var at = _lastSent + heartbeat;
    if (_ackBy case final ack?) at = min(at, ack);
    if (_closingSince != null) return min(at, _shutdownsSent == 0 ? _closingSince! : _lastSent + _sendInterval);
    final last = _sent.last;
    if (_mayAdvance) {
      at = min(at, max(_pendingSince! + _collect, last.at + _sendInterval));
    } else if (last.end != _sent.first.end && _lastSent - _lastHeard < _quietAfter) {
      at = min(at, last.at + _retransmitAfter + _ackDelay);
    }
    return at;
  }

  bool get _mayAdvance =>
      _pendingSince != null &&
      _end > _sent.last.end &&
      _bytes(_between(_sent.first.end, _sent.last.end)) < _windowBytes;

  List<Uint8List> poll(int now) {
    if (now < nextAt) return const [];
    _sendNow = false;
    _ackBy = null;
    _lastSent = now;
    if (_closingSince != null) {
      _shutdownsSent++;
      return _instruction(_sent.first, shutdownState, _sent.first.end, now);
    }
    if (_mayAdvance) {
      var end = _sent.last.end;
      for (var bytes = 0; end < _end && bytes < _stateBytes; end++) {
        bytes += _size(_events[end - _firstEvent]);
      }
      final likely = _likely(now);
      _addSent(end, now);
      if (end == _end) _pendingSince = null;
      final base = _bytes(_between(_sent.first.end, end)) <= 1000 ? _sent.first : likely;
      return _instruction(base, _sent.last.num, end, now);
    }
    if (_sent.last.end != _sent.first.end) {
      _sent.last.at = now;
    } else {
      _addSent(_end, now);
    }
    return _instruction(_sent.first, _sent.last.num, _sent.last.end, now);
  }

  void _addSent(int end, int now) {
    _sent.add(_Sent(nextStateNum, end, now));
    _dropMiddle(_sent);
  }

  static void _dropMiddle(List<Object> states) {
    if (states.length > _maxStates) states.removeAt(_maxStates ~/ 2);
  }

  List<Uint8List> _instruction(_Sent base, int num, int end, int now) => [
    for (final part in _fragments.split(
      Instruction(
        oldNum: base.num,
        newNum: num,
        ackNum: _newestReceived,
        throwawayNum: _sent.first.num,
        diff: encodeUserEvents(_between(base.end, end)),
      ).encode(),
    ))
      _packet(part, now),
  ];

  Uint8List _packet(Uint8List payload, int now) {
    int? reply;
    if (_toAnswer case final answer? when now - answer.at < 1000) reply = (answer.timestamp + now - answer.at) & 0xffff;
    _toAnswer = null;
    return Packet(sequence: _sequence++, timestamp: now & 0xffff, reply: reply, payload: payload).seal(_ocb);
  }

  void receive(Uint8List datagram, int now) {
    final packet = Packet.open(_ocb, datagram);
    if (packet == null) return;
    if (packet.sequence >= _expectedSequence) {
      _expectedSequence = packet.sequence + 1;
      _lastHeard = now;
      heard = true;
      _toAnswer = (timestamp: packet.timestamp, at: now);
      if (packet.reply case final reply?) _measure((now - reply) & 0xffff);
    }
    try {
      final message = _fragments.join(packet.payload);
      if (message == null) return;
      final instruction = Instruction.decode(message);
      if (!instruction.understood) {
        incompatible = true;
        return;
      }
      _acknowledged(instruction.ackNum);
      _take(instruction, now);
    } on FormatException {
      return;
    }
  }

  void _measure(int sample) {
    if (sample >= 5000) return;
    final smoothed = _smoothedRtt;
    if (smoothed == null) {
      _smoothedRtt = sample.toDouble();
      _rttVariation = sample / 2;
    } else {
      _rttVariation = 0.75 * _rttVariation + 0.25 * (smoothed - sample).abs();
      _smoothedRtt = 0.875 * smoothed + 0.125 * sample;
    }
  }

  void _acknowledged(int num) {
    if (num == shutdownState) {
      if (_closingSince != null) closeAcknowledged = true;
      return;
    }
    if (_sent.every((s) => s.num != num)) return;
    _sent.removeWhere((s) => s.num < num);
    _events.removeRange(0, _sent.first.end - _firstEvent);
    _firstEvent = _sent.first.end;
  }

  void _take(Instruction instruction, int now) {
    final num = instruction.newNum;
    if (num == shutdownState && serverClosed) {
      _ackBy = now;
      return;
    }
    if (serverClosed || (num != shutdownState && num <= _newestReceived)) return;
    if (!_received.contains(instruction.oldNum)) return;
    final change = HostChange.decode(instruction.diff);
    _received
      ..removeWhere((n) => n < instruction.throwawayNum)
      ..add(num);
    _dropMiddle(_received);
    _newestReceived = num;
    if (num == shutdownState) {
      serverClosed = true;
      _ackBy = now;
    } else if (instruction.diff.isNotEmpty) {
      _ackBy = min(_ackBy ?? now + _ackDelay, now + _ackDelay);
    }
    onState((oldNum: instruction.oldNum, newNum: num, kept: _received, change: change));
  }
}
