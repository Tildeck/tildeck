import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/relay.dart';
import 'package:tildeck/vault/vault.dart';

import 'test_secrets.dart';

void useRealSockets() {
  final before = HttpOverrides.current;
  HttpOverrides.global = null;
  addTearDown(() => HttpOverrides.global = before);
}

class FakeRelay {
  FakeRelay._(this._server) {
    _server.listen(_serve);
  }

  static Future<FakeRelay> start() async => FakeRelay._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final targets = <String>[];
  final agents = <String>[];
  final tokens = <String?>[];
  final paths = <String>[];
  final _open = <WebSocket>[];

  final httpStatuses = <int>[];
  final refusals = <String>[];
  var answers = true;
  var greeting = const <int>[];
  final unknownTokens = <String>{};
  (String, int) Function(String host, int port) resolve = (host, port) => (host, port);

  int get port => _server.port;
  String get address => 'http://127.0.0.1:$port';

  SyncAccount account([String? token]) => SyncAccount(
    server: address,
    email: 'dana@example.com',
    deviceId: 'device',
    deviceName: 'Laptop',
    token: token ?? testSecret(),
  );

  RelayRoute route({String agentId = 'agent-1', String name = 'Office', SyncAccount? account}) =>
      RelayRoute(agentId: agentId, name: name, account: account ?? this.account());

  Future<void> close() => _server.close(force: true);

  Future<void> endAll([String? code]) async {
    for (final socket in [..._open]) {
      if (code != null) socket.add(jsonEncode({'error': code}));
      await socket.close();
    }
  }

  Future<void> _serve(HttpRequest request) async {
    paths.add(request.uri.path);
    if (httpStatuses.isNotEmpty) {
      request.response.statusCode = httpStatuses.removeAt(0);
      return request.response.close().ignore();
    }
    final token = request.headers.value('authorization')?.replaceFirst('Bearer ', '');
    tokens.add(token);
    if (request.headers.value('tildeck-protocol') != '1') {
      request.response.statusCode = 400;
      return request.response.close().ignore();
    }
    final socket = await WebSocketTransformer.upgrade(request, compression: CompressionOptions.compressionOff);
    _open.add(socket);
    unawaited(socket.done.whenComplete(() => _open.remove(socket)));
    if (unknownTokens.contains(token)) return _refuse(socket, 'unauthorized');
    if (refusals.isNotEmpty) return _refuse(socket, refusals.removeAt(0));

    Socket? machine;
    socket.listen((message) async {
      if (message is List<int>) return machine?.add(message);
      final {'agent_id': String agent, 'host': String host, 'port': int port} = jsonDecode('$message') as Map;
      agents.add(agent);
      targets.add('$host:$port');
      if (!answers) return;
      final (at, on) = resolve(host, port);
      final reached = machine = await Socket.connect(at, on);
      reached.done.ignore();
      socket.add(jsonEncode({'status': 'connected'}));
      if (greeting.isNotEmpty) socket.add(greeting);
      reached.listen((data) => socket.add(Uint8List.fromList(data)), onDone: socket.close, onError: (_) {});
    }, onDone: () => machine?.destroy());
  }

  void _refuse(WebSocket socket, String code) {
    socket.add(jsonEncode({'error': code}));
    socket.close().ignore();
  }
}
