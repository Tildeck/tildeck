import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tildeck_mssql/tildeck_mssql.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<Object?> openedAgainst(void Function(Socket client) answer) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(answer);
    final client = MssqlClient(
      await Socket.connect(server.address, server.port),
      username: 'sa',
      password: '',
      database: 'master',
    );
    final problem = await client.opened.then<Object?>((_) => null, onError: (Object e) => e);
    await client.closed;
    await server.close();
    return problem;
  }

  testWidgets('the SQL Server driver runs on Windows', (tester) async {
    const prelogin = 0x12;
    final asked = <int>[];
    final [hungUp, garbled] = (await tester.runAsync(
      () async => [
        await openedAgainst(
          (client) => client.listen((data) {
            asked.addAll(data);
            client.destroy();
          }, onError: (_) {}),
        ),
        await openedAgainst(
          (client) =>
              client.listen((_) => client.add(utf8.encode('HTTP/1.1 400 Bad Request\r\n\r\n')), onError: (_) {}),
        ),
      ],
    ))!;
    expect(asked.first, prelogin);
    for (final problem in [hungUp, garbled]) {
      expect(problem, isA<MssqlRefusal>().having((e) => e.byServer, 'byServer', isFalse));
    }
  }, skip: !Platform.isWindows);

  testWidgets('the driver needs nothing that Windows does not have', (tester) async {
    final driver = '${File(Platform.resolvedExecutable).parent.path}\\tildeck_mssql.dll';
    final listed = (await tester.runAsync(() => Process.run('objdump', ['-p', driver])))!;
    final needed = [for (final match in RegExp(r'DLL Name: (\S+)').allMatches('${listed.stdout}')) match[1]!];
    expect(needed, contains('KERNEL32.dll'));
    final system = '${Platform.environment['SystemRoot']}\\System32';
    expect(needed.where((name) => !name.startsWith('api-ms-win-') && !File('$system\\$name').existsSync()), isEmpty);
  }, skip: !Platform.isWindows);
}
