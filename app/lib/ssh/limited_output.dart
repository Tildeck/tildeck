import 'dart:async';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

const mostCommandOutput = 8 * 1024 * 1024;

class TooMuchOutput implements Exception {
  const TooMuchOutput();
}

Future<Uint8List> outputOf(SSHSession session, {required Duration within, int atMost = mostCommandOutput}) async {
  final output = BytesBuilder(copy: false);
  final ended = Completer<void>();
  void add(Uint8List piece) {
    output.add(piece);
    if (output.length > atMost && !ended.isCompleted) ended.completeError(const TooMuchOutput());
  }

  session.stderr.listen((_) {}, onError: (Object _) {});
  final reading = session.stdout.listen(
    add,
    onError: (Object e) => ended.isCompleted ? null : ended.completeError(e),
    onDone: () => ended.isCompleted ? null : ended.complete(),
  );
  try {
    await ended.future.timeout(within);
    return output.takeBytes();
  } finally {
    reading.cancel().ignore();
    session.channel.destroy();
  }
}
