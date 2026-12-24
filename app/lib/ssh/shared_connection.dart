import 'package:dartssh2/dartssh2.dart';

final _connectionOf = Expando<SSHClient>();
final _holds = Expando<int>();
final _closeWhenFree = Expando<bool>();

Future<SftpClient> openSftpOn(SSHClient client) async {
  final sftp = await client.sftp();
  _connectionOf[sftp] = client;
  return sftp;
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
  if (left == 0 && _closeWhenFree[client] == true) client.close();
}

void closeConnection(SSHClient client) {
  if ((_holds[client] ?? 0) > 0) {
    _closeWhenFree[client] = true;
  } else {
    client.close();
  }
}
