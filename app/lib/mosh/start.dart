import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

const defaultMoshCommand = 'mosh-server new -s -c 256 -l LANG=en_US.UTF-8';

const _otherLocaleCommand = 'mosh-server new -s -c 256 -l LANG=C.UTF-8';

class MoshServer {
  const MoshServer(this.port, this.key);
  final int port;
  final Uint8List key;
}

enum MoshStartProblem { missing, failed }

class MoshStartException implements Exception {
  const MoshStartException(this.problem, [this.output = '']);
  final MoshStartProblem problem;

  final String output;
}

Future<MoshServer> startMoshServer(
  SSHClient client, {
  String? command,
  Map<String, String> environment = const {},
  Duration timeout = const Duration(seconds: 15),
}) async {
  Future<MoshServer> run(String line) async {
    final session = await client.execute(line, environment: environment.isEmpty ? null : environment);
    final output = BytesBuilder(copy: false);
    await Future.wait([
      session.stdout.forEach(output.add),
      session.stderr.forEach(output.add),
      session.done,
    ]).timeout(timeout, onTimeout: () => const []);
    final exitCode = await session.waitForExit(timeout: const Duration(seconds: 1));
    session.close();
    final text = utf8.decode(output.takeBytes(), allowMalformed: true);
    final server = readMoshConnect(text);
    if (server != null) return server;
    throw MoshStartException(exitCode == 127 ? MoshStartProblem.missing : MoshStartProblem.failed, _withoutKey(text));
  }

  if (command != null) return run(command);
  try {
    return await run(defaultMoshCommand);
  } on MoshStartException catch (e) {
    if (e.problem == MoshStartProblem.missing) rethrow;
    return run(_otherLocaleCommand);
  }
}

final _connectLine = RegExp(r'^\s*MOSH CONNECT (\d{1,5}) ([A-Za-z0-9+/]{22})\s*$', multiLine: true);

MoshServer? readMoshConnect(String output) {
  final match = _connectLine.firstMatch(output);
  if (match == null) return null;
  final port = int.parse(match.group(1)!);
  if (port == 0 || port > 65535) return null;
  return MoshServer(port, base64.decode('${match.group(2)}=='));
}

String _withoutKey(String output) =>
    output.split('\n').where((line) => !line.contains('MOSH CONNECT')).join('\n').trim();

class DirectSocket implements SSHSocket {
  DirectSocket._(this._socket) : address = _socket.remoteAddress;

  static Future<DirectSocket> connect(String host, int port, {Duration? timeout}) async =>
      DirectSocket._(await Socket.connect(host, port, timeout: timeout));

  final Socket _socket;
  final InternetAddress address;

  @override
  Stream<Uint8List> get stream => _socket;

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
