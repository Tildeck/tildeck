import 'package:dartssh2/dartssh2.dart';

import 'ssh_connector.dart' show lostConnection;

final _connectionOf = Expando<SSHClient>();
final _holds = Expando<int>();
final _whenFree = Expando<void Function()>();

Future<SftpClient> openSftpOn(SSHClient client) async {
  try {
    final sftp = await client.sftp();
    _connectionOf[sftp] = client;
    return sftp;
  } on SSHChannelOpenError {
    rethrow;
  } catch (_) {
    if (client.isClosed) throw lostConnection(client);
    rethrow;
  }
}

SSHClient? connectionOf(SftpClient sftp) => _connectionOf[sftp];

void holdConnection(SftpClient sftp) {
  final client = _connectionOf[sftp];
  if (client != null) _holds[client] = (_holds[client] ?? 0) + 1;
}

void releaseConnection(SftpClient sftp) {
  final client = _connectionOf[sftp];
  if (client == null) return;
  final left = (_holds[client] ?? 1) - 1;
  _holds[client] = left;
  if (left == 0) _whenFree[client]?.call();
}

void closeWhenFree(SSHClient client, void Function() close) =>
    (_holds[client] ?? 0) > 0 ? _whenFree[client] = close : close();
