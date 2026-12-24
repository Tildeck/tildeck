import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';

void main() {
  Future<void> expectProblem(void Function(Socket) onClient, ConnectProblem problem) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final clients = <Socket>[];
    addTearDown(() async {
      for (final client in clients) {
        client.destroy();
      }
      await server.close();
    });
    server.listen((client) {
      clients.add(client);
      client.listen((_) {}, onError: (_) {});
      onClient(client);
    });
    final connector = SshConnector(knownHosts: MemoryKnownHosts(), timeout: const Duration(milliseconds: 500));

    await expectLater(
      connector.connect(
        ConnectionTarget(host: '127.0.0.1', port: server.port, username: 'user', password: ''),
        promptHostKey: ({required target, required presented, required status, previous}) async => true,
      ),
      throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', problem)),
    );
  }

  test('a server that accepts and says nothing times out', () => expectProblem((_) {}, ConnectProblem.timeout));

  test(
    'a server that hangs up before its key is seen did not refuse the password',
    () => expectProblem((client) => client.destroy(), ConnectProblem.disconnected),
  );
}
