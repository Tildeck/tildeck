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
    _screens = MoshScreens(terminal);
    _predictor = TypingPredictor(terminal);
    _connection = MoshConnection(address, server.port, server.key, onState: _show, onSilence: () => onSilence());
    resize(terminal.viewWidth, terminal.viewHeight);
  }

  final Terminal terminal;

  final void Function(String text) onOutput;
  final void Function() onSilence;

  late final MoshScreens _screens;
  late final TypingPredictor _predictor;
  late final MoshConnection _connection;
  final _elapsed = Stopwatch()..start();
  (int, int)? _size;
  bool _closed = false;

  static final _cursorMove = RegExp(r'\x1b\[\d+;\d+H');

  Future<void> get ready => _connection.ready;
  Future<void> get done => _connection.done;
  bool get answered => _connection.answered;
  bool get incompatible => _connection.incompatible;
  Duration? get silence => _connection.silence;

  void _show(HostState state) {
    if (_closed) return;
    if (_predictor.drawn) _screens.restore();
    _screens.before(state.oldNum, oldestNeeded: state.oldestNeeded);
    final text = utf8.decode(state.change.output, allowMalformed: true);
    if (text.isNotEmpty) terminal.write(text);
    _screens.after(state.newNum);
    _predictor
      ..answered(state.change.echoAck, rtt: _connection.rtt, now: _elapsed.elapsedMilliseconds)
      ..draw();
    terminal.notifyListeners();
    if (text.isNotEmpty) onOutput(text.replaceAll(_cursorMove, '\r\n'));
  }

  void write(Uint8List keys) {
    if (_predictor.drawn) _screens.restore();
    _predictor
      ..typed(
        utf8.decode(keys, allowMalformed: true),
        stateNum: _connection.nextStateNum,
        rtt: _connection.rtt,
        now: _elapsed.elapsedMilliseconds,
      )
      ..draw();
    if (_predictor.drawn) terminal.notifyListeners();
    _connection.write(keys);
  }

  void resize(int width, int height) {
    if (_size == (width, height)) return;
    _size = (width, height);
    if (_predictor.drawn) _screens.restore();
    _predictor
      ..forget(_connection.nextStateNum)
      ..draw();
    _connection.resize(width, height);
  }

  void close() {
    _closed = true;
    _connection.close();
  }
}
