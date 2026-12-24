import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'transport.dart';
import 'wire.dart';

class _ClockCountingSleep {
  int _wall = DateTime.now().millisecondsSinceEpoch;
  int _elapsed = 0;

  int get now {
    final wall = DateTime.now().millisecondsSinceEpoch;
    if (wall > _wall) _elapsed += wall - _wall;
    _wall = wall;
    return _elapsed;
  }
}

class MoshConnection {
  MoshConnection(
    this.address,
    this.port,
    Uint8List key, {
    required void Function(HostState state) onState,
    required this.onSilence,
  }) {
    _transport = MoshTransport(key, now: _clock.now, onState: onState);
    unawaited(_open());
  }

  final InternetAddress address;
  final int port;

  final void Function() onSilence;
  final _clock = _ClockCountingSleep();
  late final MoshTransport _transport;

  static const _hopAfter = 5000;
  static const _hopAfterError = 1000;

  static const _lateAfter = 6500;
  static const _farewell = Duration(seconds: 4);

  RawDatagramSocket? _socket;
  RawDatagramSocket? _previous;
  int? _openedAt;
  bool _opening = false;
  bool _broken = false;
  Timer? _timer;
  Timer? _farewellTimer;
  bool _disposed = false;
  bool _late = false;

  final _ready = Completer<void>();
  final _done = Completer<void>();
  final _released = Completer<void>();

  Future<void> get ready => _ready.future;

  Future<void> get done => _done.future;

  Future<void> get released => _released.future;

  bool get answered => _ready.isCompleted;

  bool get incompatible => _transport.incompatible;

  double? get rtt => _transport.rtt;

  int get nextStateNum => _transport.nextStateNum;

  Duration? get silence {
    final silent = _transport.unansweredFor(_clock.now);
    return silent > _lateAfter && !_done.isCompleted ? Duration(milliseconds: silent) : null;
  }

  void write(Uint8List keys) => _add(KeysEvent(keys));

  void resize(int width, int height) => _add(ResizeEvent(width, height));

  void _add(UserEvent event) {
    _transport.add(event, _clock.now);
    _pump();
  }

  Future<void> _open() async {
    if (_opening || _disposed) return;
    _opening = true;
    _openedAt = _clock.now;
    try {
      final any = address.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4;
      final socket = await RawDatagramSocket.bind(any, 0);
      if (_disposed) return socket.close();
      _previous?.close();
      _previous = _socket;
      _socket = socket;
      _openedAt = _clock.now;
      _broken = false;
      socket.listen(
        (event) {
          if (event == RawSocketEvent.read) _read(socket);
        },
        onError: (Object _) => _failed(socket),
        onDone: () => _failed(socket),
      );
      _transport.announce();
    } on SocketException {
      _broken = true;
    } finally {
      _opening = false;
    }
    _pump();
  }

  void _failed(RawDatagramSocket socket) {
    if (_disposed || socket != _socket) return;
    _broken = true;
    _pump();
  }

  void _read(RawDatagramSocket socket) {
    for (var datagram = socket.receive(); datagram != null; datagram = socket.receive()) {
      _transport.receive(datagram.data, _clock.now);
    }
    if (_transport.heard && !_ready.isCompleted) _ready.complete();
    if (_transport.serverClosed) _finish();
    if (_transport.closeAcknowledged) return _release();
    _pump();
  }

  void _pump() {
    if (_disposed) return;
    final now = _clock.now;
    final socket = _socket;
    if (socket != null && !_broken) {
      try {
        for (final datagram in _transport.poll(now)) {
          socket.send(datagram, address, port);
        }
      } on SocketException {
        _broken = true;
      }
    }
    if (_transport.gaveUpClosing) return _release();
    final silent = _transport.unansweredFor(now);
    final hop = _broken || silent > _hopAfter;
    if (hop && now - _openedAt! > (_broken ? _hopAfterError : _hopAfter)) unawaited(_open());
    if (_late || silence != null) {
      _late = silence != null;
      onSilence();
    }
    _timer?.cancel();
    final idle = socket == null || _broken;
    final wait = idle ? 1000 : (_transport.nextAt - now).clamp(1, silent > MoshTransport.heartbeat ? 1000 : 3000);
    _timer = Timer(Duration(milliseconds: wait), _pump);
  }

  void _finish() {
    if (_done.isCompleted) return;
    _late = false;
    _done.complete();
    _farewellTimer = Timer(_farewell, _release);
  }

  void close() {
    if (_disposed || _done.isCompleted) return;
    _transport.close(_clock.now);
    _finish();
    _pump();
  }

  void _release() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _farewellTimer?.cancel();
    _previous?.close();
    _socket?.close();
    _finish();
    _farewellTimer?.cancel();
    _released.complete();
  }
}
