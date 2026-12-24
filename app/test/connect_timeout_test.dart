import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';

void main() {
  test('a server that accepts and says nothing times out', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((_) {});
    final connector = SshConnector(knownHosts: MemoryKnownHosts(), timeout: const Duration(milliseconds: 300));

    await expectLater(
      connector.connect(
        ConnectionTarget(host: '127.0.0.1', port: server.port, username: 'user', password: ''),
        promptHostKey: ({required target, required presented, required status, previous}) async => true,
      ),
      throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', ConnectProblem.timeout)),
    );
  });
}
