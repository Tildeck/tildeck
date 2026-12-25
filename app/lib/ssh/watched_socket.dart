import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'ssh_connector.dart' show ConnectException;

class WatchedSocket implements SSHSocket {
  WatchedSocket(this._socket, {this.address, this.refusal});

  final SSHSocket _socket;
  final InternetAddress? address;
  final ConnectException? Function()? refusal;

  static const pieceSize = 16 * 1024;

  bool _heard = false;

  bool takeHeard() {
    final heard = _heard;
    _heard = false;
    return heard;
  }

  @override
  late final Stream<Uint8List> stream = _socket.stream.asyncExpand(_inPieces);

  Stream<Uint8List> _inPieces(Uint8List chunk) async* {
    _heard = true;
    for (var at = 0; at < chunk.length; at += pieceSize) {
      yield Uint8List.sublistView(chunk, at, min(at + pieceSize, chunk.length));
      await _turnOfTheEventLoop();
    }
  }

  static Future<void> _turnOfTheEventLoop() => Future.delayed(Duration.zero);

  @override
  StreamSink<List<int>> get sink => _socket.sink;

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> close() => _socket.close();

  @override
  void destroy() => _socket.destroy();

  @override
  Future<void> flush() => _socket.flush();
}

class PlainSocket implements SSHSocket {
  PlainSocket(this._socket, [Stream<Uint8List>? stream]) : stream = stream ?? _socket {
    _socket.setOption(SocketOption.tcpNoDelay, true);
  }

  final Socket _socket;

  @override
  final Stream<Uint8List> stream;

  @override
  StreamSink<List<int>> get sink => _socket;

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> close() => _socket.close();

  @override
  void destroy() => _socket.destroy();

  @override
  Future<void> flush() => _socket.flush();
}
