import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'database_connection.dart';

const _openingLimit = Duration(seconds: 10);
const _goodbyeLimit = Duration(seconds: 2);

const _administrativelyProhibited = 1;
const _resourceShortage = 4;

Future<Socket> dialThrough(SSHClient client, String host, int port) async {
  if (client.isClosed) throw const DatabaseException(DatabaseProblem.disconnected);
  final opening = client.forwardLocal(host, port);
  try {
    return ChannelSocket(await opening.timeout(_openingLimit));
  } on TimeoutException {
    opening.then((late) => late.destroy()).ignore();
    throw const DatabaseException(DatabaseProblem.timeout);
  } on SSHChannelOpenError catch (e) {
    throw DatabaseException(switch (e.code) {
      _administrativelyProhibited => DatabaseProblem.forwardingOff,
      _resourceShortage => DatabaseProblem.noFreeChannel,
      _ => DatabaseProblem.unreachable,
    }, e.description);
  } catch (_) {
    throw const DatabaseException(DatabaseProblem.disconnected);
  }
}

class ChannelSocket extends Stream<Uint8List> implements Socket {
  ChannelSocket(this._channel);

  final SSHForwardChannel _channel;
  var _leaving = false;

  // Without the copy large answers are corrupted: dartssh2 reuses its buffer while a driver still holds the last piece.
  late final Stream<Uint8List> _incoming = _channel.stream.map(Uint8List.fromList);

  @override
  Encoding encoding = utf8;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _incoming.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  void add(List<int> data) {
    if (!_leaving) _channel.sink.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) => destroy();

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(add);

  @override
  Future<void> flush() => _channel.flush();

  @override
  Future<void> close() {
    destroy();
    return done;
  }

  @override
  void destroy() {
    if (_leaving) return;
    _leaving = true;
    _channel.sink.close().ignore();
    _channel.done.timeout(_goodbyeLimit, onTimeout: _channel.destroy).ignore();
  }

  @override
  Future<void> get done => _channel.done;

  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  Uint8List getRawOption(RawSocketOption option) => option.value;

  @override
  void setRawOption(RawSocketOption option) {}

  @override
  int get port => 0;

  @override
  int get remotePort => 0;

  @override
  InternetAddress get address => InternetAddress.loopbackIPv4;

  @override
  InternetAddress get remoteAddress => InternetAddress.loopbackIPv4;

  @override
  void write(Object? object) => add(encoding.encode('$object'));

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) => write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) => write('$object\n');
}
