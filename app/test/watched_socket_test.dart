import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/watched_socket.dart';

import 'shell_harness.dart' show FakeConnection;

class Flood extends FakeConnection {
  Flood(this.chunks);
  final List<Uint8List> chunks;

  @override
  Stream<Uint8List> get stream => Stream.fromIterable(chunks);
}

void main() {
  test('a flood of data leaves the event loop a turn between its pieces', () async {
    final chunks = [for (var i = 0; i < 4; i++) Uint8List(100 * 1024)..fillRange(0, 100 * 1024, i)];
    final socket = WatchedSocket(Flood(chunks));
    var turns = 0;
    var arriving = true;
    void turn() {
      turns++;
      if (arriving) Timer.run(turn);
    }

    Timer.run(turn);
    final received = BytesBuilder();
    var pieces = 0;
    await for (final piece in socket.stream) {
      pieces++;
      received.add(piece);
    }
    arriving = false;
    expect(received.toBytes(), [for (final chunk in chunks) ...chunk]);
    expect(pieces, 28);
    expect(turns, greaterThanOrEqualTo(pieces - 1));
    expect((socket.takeHeard(), socket.takeHeard()), (true, false));
  });

  test('a small request leaves at once, also while an earlier one is not confirmed yet', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final socket = await Socket.connect(server.address, server.port);
    PlainSocket(socket);
    const tcp = 6, noDelay = 1;
    final option = socket.getRawOption(RawSocketOption(tcp, noDelay, Uint8List(4)));
    expect(option, contains(isNot(0)));
    socket.destroy();
    await server.close();
  });
}
