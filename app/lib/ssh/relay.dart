import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../server_check.dart' show kProtocolVersion;
import '../vault/models.dart' show RelayEntry;
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'ssh_connector.dart' show ConnectException, ConnectProblem;

class RelayRoute {
  RelayRoute({required this.agentId, required this.name, required SyncAccount this._account}) : _vault = null;

  RelayRoute.of(PersonalVault vault, RelayEntry relay)
    : agentId = relay.agentId,
      name = relay.name,
      _vault = vault,
      _account = vault.account;

  final String agentId;
  final String name;
  final PersonalVault? _vault;
  SyncAccount? _account;

  SyncAccount? get account {
    if (_vault case final vault? when vault.isUnlocked) _account = vault.account;
    return _account;
  }
}

const relayAnswerTimeout = Duration(seconds: 20);

Future<RelaySocket> connectThroughRelay(
  RelayRoute relay,
  String host,
  int port, {
  Duration timeout = const Duration(seconds: 15),
  Duration answerTimeout = relayAnswerTimeout,
}) async {
  final account = relay.account;
  if (account == null) throw const ConnectException(ConnectProblem.relayRefused);
  final server = Uri.parse(account.server);
  final socket = await _openWebSocket(server, account.token, timeout);
  final opening = RelaySocket._(socket, agent: relay.name, server: server.host);
  try {
    socket.add(jsonEncode({'agent_id': relay.agentId, 'host': host, 'port': port}));
    await opening._connected.future.timeout(
      answerTimeout,
      onTimeout: () => throw ConnectException(ConnectProblem.timeout, null, server.host),
    );
    return opening;
  } catch (_) {
    opening.destroy();
    rethrow;
  }
}

Future<WebSocket> _openWebSocket(Uri server, String token, Duration timeout) async {
  final http = HttpClient();
  final connecting = WebSocket.connect(
    '${server.replace(scheme: server.isScheme('https') ? 'wss' : 'ws', path: '${server.path}/api/relay/connect')}',
    headers: {'Authorization': 'Bearer $token', 'Tildeck-Protocol': '$kProtocolVersion'},
    compression: CompressionOptions.compressionOff,
    customClient: http,
  );
  try {
    return await connecting.timeout(timeout);
  } on TimeoutException {
    connecting.then((late) => late.close()).ignore();
    throw ConnectException(ConnectProblem.timeout, null, server.host);
  } on WebSocketException catch (e) {
    final status = e.httpStatusCode;
    final refused = status != null && status < 500;
    throw ConnectException(
      refused ? ConnectProblem.relayUnsupported : ConnectProblem.unreachable,
      e.message,
      server.host,
    );
  } on IOException catch (e) {
    throw ConnectException(ConnectProblem.unreachable, '$e', server.host);
  } finally {
    http.close(force: true);
  }
}

class RelaySocket implements SSHSocket {
  RelaySocket._(this._socket, {required this.agent, required this.server}) {
    final arriving = _socket.listen(_receive, onError: (_) {}, onDone: _ended);
    _incoming
      ..onPause = arriving.pause
      ..onResume = arriving.resume
      ..onCancel = arriving.resume;
    _outgoing.stream.listen(_send, onDone: _socket.close);
  }

  final WebSocket _socket;
  final String agent;
  final String server;

  static const pieceSize = 32 * 1024;

  final _connected = Completer<void>();
  final _incoming = StreamController<Uint8List>();
  final _outgoing = StreamController<List<int>>(sync: true);

  ConnectException? _refusal;
  ConnectException? get refusal => _refusal;

  void _receive(Object? message) {
    if (message is List<int>) {
      if (_connected.isCompleted) _incoming.add(message is Uint8List ? message : Uint8List.fromList(message));
      return;
    }
    final answer = switch (_decoded(message)) {
      final Map<String, Object?> json => json,
      _ => const <String, Object?>{},
    };
    if (answer['status'] == 'connected') {
      if (!_connected.isCompleted) _connected.complete();
    } else if (answer['error'] case final String code) {
      _refusal ??= _refusalOf(code);
      if (!_connected.isCompleted) _connected.completeError(_refusal ?? _dropped(code));
    }
  }

  static Object? _decoded(Object? message) {
    try {
      return jsonDecode('$message');
    } on FormatException {
      return null;
    }
  }

  void _ended() {
    if (!_connected.isCompleted) _connected.completeError(_dropped());
    _incoming.close();
  }

  ConnectException _dropped([String? detail]) => ConnectException(ConnectProblem.disconnected, detail, server);

  ConnectException? _refusalOf(String code) => switch (code) {
    'relay_agent_offline' => ConnectException(ConnectProblem.relayOffline, code, agent),
    'relay_agent_not_found' => ConnectException(ConnectProblem.relayMissing, code, agent),
    'relay_address_not_allowed' || 'invalid_request' => ConnectException(ConnectProblem.relayNotAllowed, code, agent),
    'relay_address_unreachable' => ConnectException(ConnectProblem.unreachable, code),
    'relay_disabled' => ConnectException(ConnectProblem.relayTurnedOff, code, server),
    'relay_too_many_connections' => ConnectException(ConnectProblem.relayFull, code, server),
    'rate_limited' => ConnectException(ConnectProblem.relayRateLimited, code, server),
    'database_unavailable' => ConnectException(ConnectProblem.relayServerFailing, code, server),
    'unauthorized' ||
    'token_expired' ||
    'device_revoked' ||
    'account_disabled' ||
    'account_deletion_scheduled' ||
    'email_not_verified' ||
    'totp_setup_required' ||
    'unsupported_protocol' => ConnectException(ConnectProblem.relayRefused, code, server),
    _ => null,
  };

  void _send(List<int> bytes) {
    if (_socket.readyState != WebSocket.open) return;
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    for (var at = 0; at < data.length; at += pieceSize) {
      _socket.add(Uint8List.sublistView(data, at, min(at + pieceSize, data.length)));
    }
  }

  @override
  Stream<Uint8List> get stream => _incoming.stream;

  @override
  StreamSink<List<int>> get sink => _outgoing;

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> close() => _outgoing.close();

  @override
  void destroy() => _outgoing.close().ignore();

  @override
  Future<void> flush() async {}
}
