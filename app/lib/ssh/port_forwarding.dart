import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../terminal/terminal_options.dart' show reconnectDelays, steadyConnection;
import '../vault/models.dart';
import 'ssh_connector.dart';

/// A rule that is running: its connection, and what it listens on.
class ActiveForward {
  ActiveForward(this.rule, this._client);

  final PortForwardEntry rule;
  final SSHClient _client;

  ServerSocket? _server;
  SSHRemoteForward? _remote;
  SSHDynamicForward? _dynamic;
  final _open = <Socket>{};

  /// The port actually listened on (a rule may ask for any free port).
  int? boundPort;

  /// Connections carried so far.
  int connections = 0;

  Future<void> stop() async {
    await _server?.close();
    final remote = _remote;
    if (remote != null) {
      // SSHRemoteForward.close() cancels without waiting, and closing the
      // client next would fail that request unhandled: cancel first.
      try {
        await _client.cancelForwardRemote(remote).timeout(const Duration(seconds: 2));
      } catch (_) {}
      remote.close();
    }
    await _dynamic?.close();
    for (final s in _open.toList()) {
      s.destroy();
    }
    _client.close();
  }
}

enum ForwardProblem { connectFailed, portInUse, portNotAllowed, addressNotHere, refusedByServer, failed }

class ForwardException implements Exception {
  const ForwardException(this.problem);
  final ForwardProblem problem;
}

class ForwardCancelled implements Exception {
  const ForwardCancelled();
}

const _portTakenByThisApp = -1;
const _inUse = {98, 10048, _portTakenByThisApp};
const _notAllowed = {13, 10013};
const _notHere = {99, 10049};

ForwardProblem _bindProblem(SocketException error, int port) {
  final code = error.osError?.errorCode;
  if (_inUse.contains(code)) return ForwardProblem.portInUse;
  if (_notAllowed.contains(code)) return port < 1024 ? ForwardProblem.portNotAllowed : ForwardProblem.portInUse;
  final noSuchName = error.message.startsWith('Failed host lookup');
  return _notHere.contains(code) || noSuchName ? ForwardProblem.addressNotHere : ForwardProblem.failed;
}

/// Starts [rule] over an authenticated [client]: local forwarding listens
/// here and connects out from the server, remote forwarding listens on the
/// server and connects out from here, and dynamic forwarding is a SOCKS5
/// proxy here that connects out from the server.
Future<ActiveForward> startForward(PortForwardEntry rule, SSHClient client) async {
  final active = ActiveForward(rule, client);
  try {
    switch (rule.kind) {
      case ForwardKind.local:
        final server = await ServerSocket.bind(rule.bindHost, rule.bindPort);
        active._server = server;
        active.boundPort = server.port;
        server.listen((socket) async {
          active.connections++;
          active._open.add(socket);
          try {
            final channel = await client.forwardLocal(rule.destHost, rule.destPort);
            _pipe(socket, channel, () => active._open.remove(socket));
          } catch (_) {
            socket.destroy();
            active._open.remove(socket);
          }
        });
      case ForwardKind.remote:
        final remote = await client.forwardRemote(host: rule.bindHost, port: rule.bindPort);
        if (remote == null) throw const ForwardException(ForwardProblem.refusedByServer);
        active._remote = remote;
        active.boundPort = remote.port;
        remote.connections.listen((channel) async {
          active.connections++;
          try {
            final socket = await Socket.connect(rule.destHost, rule.destPort, timeout: const Duration(seconds: 10));
            active._open.add(socket);
            _pipe(socket, channel, () => active._open.remove(socket));
          } catch (_) {
            channel.destroy();
          }
        });
      case ForwardKind.dynamic:
        final socks = await client.forwardDynamic(bindHost: rule.bindHost, bindPort: rule.bindPort);
        active._dynamic = socks;
        active.boundPort = socks.port;
    }
  } on SocketException catch (e) {
    client.close();
    throw ForwardException(_bindProblem(e, rule.bindPort));
  } on ForwardException {
    client.close();
    rethrow;
  } catch (_) {
    client.close();
    throw const ForwardException(ForwardProblem.failed);
  }
  return active;
}

/// Copies bytes both ways until either side closes, then closes the other.
void _pipe(Socket socket, SSHForwardChannel channel, VoidCallback onClosed) {
  var closed = false;
  void close() {
    if (closed) return;
    closed = true;
    socket.destroy();
    channel.destroy();
    onClosed();
  }

  socket.listen(
    (data) => channel.sink.add(data),
    onDone: () => channel.sink.close(),
    onError: (_) => close(),
    cancelOnError: true,
  );
  channel.stream.listen(
    (Uint8List data) => socket.add(data),
    onDone: close,
    onError: (_) => close(),
    cancelOnError: true,
  );
  channel.done.then((_) => close(), onError: (_) => close());
}

typedef RuleConnect = Future<SSHClient> Function({required bool attended});

class _Run {
  _Run(this.rule, this.connect, {required this.keepTrying});

  final PortForwardEntry rule;
  final RuleConnect connect;

  bool keepTrying;

  ActiveForward? active;
  Timer? timer;
  late DateTime openedAt;
  int? retryIn;
  int attempt = 0;
}

/// while the vault is locked, like open sessions.
class ForwardManager extends ChangeNotifier {
  ForwardManager({this.now = DateTime.now});

  final DateTime Function() now;
  final _runs = <String, _Run>{};
  final _problems = <String, (ForwardProblem, ConnectException?)>{};
  var _disposed = false;

  bool isOn(String id) => _runs.containsKey(id);
  int get running => _runs.length;
  bool get working => _runs.values.any((run) => run.active != null);
  ActiveForward? active(String id) => _runs[id]?.active;

  int? retryIn(String id) => _runs[id]?.retryIn;
  int attemptOf(String id) => _runs[id]?.attempt ?? 0;

  ForwardProblem? problemOf(String id) => _problems[id]?.$1;
  ConnectException? causeOf(String id) => _problems[id]?.$2;

  Future<void> start(PortForwardEntry rule, RuleConnect connect, {bool keepTrying = false}) async {
    if (isOn(rule.id)) return;
    final run = _runs[rule.id] = _Run(rule, connect, keepTrying: keepTrying);
    _problems.remove(rule.id);
    _changed();
    await _open(run, attended: true);
  }

  bool _current(_Run run) => _runs[run.rule.id] == run;

  Future<void> _open(_Run run, {required bool attended}) async {
    try {
      final client = await run.connect(attended: attended);
      if (!_current(run)) return client.close();
      final active = await startForward(run.rule, client);
      if (!_current(run)) return await active.stop();
      run
        ..active = active
        ..openedAt = now()
        ..keepTrying = true;
      _problems.remove(run.rule.id);
      unawaited(client.done.then((_) => _dropped(run), onError: (_) => _dropped(run)));
    } on ForwardCancelled {
      if (_current(run)) _runs.remove(run.rule.id);
    } on ForwardException catch (e) {
      _failed(run, e.problem);
    } on ConnectException catch (e) {
      _failed(run, ForwardProblem.connectFailed, e);
    } catch (_) {
      _failed(run, ForwardProblem.connectFailed);
    }
    _changed();
  }

  void _dropped(_Run run) {
    if (!_current(run)) return;
    if (now().difference(run.openedAt) >= steadyConnection) run.attempt = 0;
    run.active?.stop().ignore();
    run.active = null;
    _failed(run, ForwardProblem.connectFailed, const ConnectException(ConnectProblem.disconnected));
    _changed();
  }

  static const _passing = {ConnectProblem.disconnected, ConnectProblem.unreachable, ConnectProblem.timeout};

  void _failed(_Run run, ForwardProblem problem, [ConnectException? cause]) {
    if (!_current(run)) return;
    _problems[run.rule.id] = (problem, cause);
    final heldByDroppedConnection = run.attempt > 0 && problem == ForwardProblem.refusedByServer;
    final passing = _passing.contains(cause?.problem) || heldByDroppedConnection;
    if (!run.keepTrying || !passing || run.attempt >= reconnectDelays.length) {
      _runs.remove(run.rule.id);
      return;
    }
    run.retryIn = reconnectDelays[run.attempt++].inSeconds;
    run.timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      run.retryIn = run.retryIn! - 1;
      if (run.retryIn! <= 0) {
        timer.cancel();
        run.retryIn = null;
        _open(run, attended: false);
      }
      _changed();
    });
  }

  Future<void> stop(String id) async {
    final run = _runs.remove(id);
    _problems.remove(id);
    run?.timer?.cancel();
    _changed();
    await run?.active?.stop();
  }

  Future<void> restart(PortForwardEntry rule, {RuleConnect? connect}) async {
    final run = _runs[rule.id];
    if (run == null) return;
    await stop(rule.id);
    await start(rule, connect ?? run.connect);
  }

  Future<void> stopAll() async {
    await Future.wait([for (final id in _runs.keys.toList()) stop(id)]);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stopAll();
    super.dispose();
  }
}
