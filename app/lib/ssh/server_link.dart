import 'package:dartssh2/dartssh2.dart';

import 'shared_connection.dart';
import 'ssh_connector.dart' show ConnectException, ConnectProblem;

typedef OwnConnection = Future<SSHClient> Function(void Function(SSHClient client) opening);

class ServerLink {
  ServerLink({required this.shared, required this.own});

  final Future<SSHClient?> Function() shared;
  final OwnConnection own;

  SSHClient? _client;
  var _isShared = false;
  final _mine = <SSHClient>{};
  Future<SSHClient>? _opening;
  var _closed = false;
  var _disconnects = 0;

  SSHClient? get current => switch (_client) {
    final client? when !client.isClosed => client,
    _ => null,
  };

  Future<SSHClient> client() async => current ?? await (_opening ??= _open().whenComplete(() => _opening = null));

  Future<SSHClient> _open() async {
    _letGo();
    final disconnects = _disconnects;
    bool isUnwanted() => _closed || disconnects != _disconnects;
    final beside = await shared();
    if (isUnwanted()) throw const ConnectException(ConnectProblem.disconnected);
    if (beside != null) {
      holdConnection(beside);
      _isShared = true;
      return _client = beside;
    }
    void opening(SSHClient client) => isUnwanted() ? client.close() : _mine.add(client);
    try {
      final client = await own(opening);
      opening(client);
      if (isUnwanted()) throw const ConnectException(ConnectProblem.disconnected);
      return _client = client;
    } catch (_) {
      _letGo();
      rethrow;
    }
  }

  void _letGo() {
    final client = _client;
    _client = null;
    if (client != null && _isShared) releaseConnection(client);
    _isShared = false;
    for (final client in _mine) {
      client.close();
    }
    _mine.clear();
  }

  void disconnect() {
    _disconnects++;
    current?.close();
    _letGo();
  }

  void close() {
    _closed = true;
    _letGo();
  }
}
