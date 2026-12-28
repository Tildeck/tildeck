import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xterm/xterm.dart';

import 'connection.dart';
import 'prediction.dart';
import 'screen.dart';
import 'start.dart';
import 'transport.dart';

class MoshSession {
  MoshSession(
    this.terminal,
    InternetAddress address,
    MoshServer server, {
    required this.onOutput,
    required this.onSilence,
  }) {
    _connection = MoshConnection(address, server.port, server.key, onState: _take, onSilence: () => onSilence());
    resize(terminal.viewWidth, terminal.viewHeight);
  }

  final Terminal terminal;

  final void Function(String text) onOutput;
  final void Function() onSilence;

  late final _screen = ServerScreen(terminal);
  late final _predictor = TypingPredictor(_screen.terminal);
  late final MoshConnection _connection;
  final _elapsed = Stopwatch()..start();
  (int, int)? _size;
  bool _shown = false;
  bool _closed = false;

  static final _cursorMove = RegExp(r'\x1b\[\d+;\d+H');

  Future<void> get ready => _connection.ready;
  Future<void> get done => _connection.done;
  Future<void> get released => _connection.released;
  bool get answered => _connection.answered;
  bool get incompatible => _connection.incompatible;
  Duration? get silence => _connection.silence;
  double? get rtt => _connection.rtt;
  Terminal get server => _screen.terminal;
  bool get inFullScreen => _screen.hasTextBelowCursor;

  void show() {
    terminal.write('\x1b[?1049h\x1b[2J\x1b[H\x1b[?1h');
    _shown = true;
    _draw();
  }

  void leaveScreen() {
    if (!_shown) return;
    _shown = false;
    _screen.showOn(terminal);
    keepScreenInScrollback(terminal);
  }

  void _take(HostState state) {
    if (_closed) return;
    final change = state.change;
    _screen.apply(change, from: state.oldNum, to: state.newNum, keep: state.kept);
    _predictor.answered(change.echoAck, rtt: _connection.rtt, now: _elapsed.elapsedMilliseconds);
    _draw();
    terminal.notifyListeners();
    if (change.text.isNotEmpty) onOutput(change.text.replaceAll(_cursorMove, '\r\n'));
  }

  void _draw() {
    if (!_shown) return;
    _screen.showOn(terminal);
    _predictor.draw(terminal);
  }

  void write(Uint8List keys) {
    _predictor.typed(
      utf8.decode(keys, allowMalformed: true),
      stateNum: _connection.nextStateNum,
      rtt: _connection.rtt,
      now: _elapsed.elapsedMilliseconds,
    );
    _draw();
    terminal.notifyListeners();
    _connection.write(keys);
  }

  void resize(int width, int height) {
    if (_size != (width, height)) {
      _size = (width, height);
      _predictor.forget(_connection.nextStateNum);
      _connection.resize(width, height);
    }
    _draw();
  }

  void close() {
    _closed = true;
    _connection.close();
  }
}
