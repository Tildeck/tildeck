import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/docker_databases.dart';
import 'package:tildeck/database/server_databases.dart';
import 'package:tildeck/ssh/server_link.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_POSTGRES_HOST'];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final skip = _host == null && _env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test PostgreSQL server' : null;

  group('a database in a container', skip: skip, () {
    late SSHClient ssh;
    late ServerDatabases databases;

    Future<SSHClient> signIn() async {
      final client = SSHClient(
        await SSHSocket.connect(_env['TILDECK_TEST_SSH_HOST']!, int.parse(_env['TILDECK_TEST_SSH_PORT'] ?? '2222')),
        username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
        onPasswordRequest: () => _env['TILDECK_TEST_SSH_PASSWORD'],
      );
      addTearDown(client.close);
      await client.authenticated;
      return client;
    }

    Future<void> write(SSHClient client, String name, String text) async {
      final session = await client.execute('set -- \$SSH_CONNECTION; umask 077; cat > "/tmp/docker-\$2$name"');
      session.stdin.add(utf8.encode(text));
      await session.stdin.close();
      await session.done;
    }

    Future<void> runsAt(SSHClient client, List<String> addresses) => write(
      client,
      '-db',
      [
        'variable ${jsonEncode('POSTGRES_PASSWORD=${_env['TILDECK_TEST_POSTGRES_PASSWORD']}')}',
        for (final address in addresses) 'address $address',
        'network shop_default\n',
      ].join('\n'),
    );

    setUp(() async {
      if (_host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test PostgreSQL server was provided.');
      ssh = await signIn();
      await runsAt(ssh, [_host!]);
      databases = ServerDatabases(ServerLink(shared: () async => ssh, own: (_) => signIn()));
      addTearDown(databases.dispose);
    });

    Future<OpenDatabase> open() async {
      await databases.find();
      await databases.chooseContainer(databases.containers!.single);
      await databases.connect(databases.draft!, save: false);
      expect(databases.problem, isNull);
      return databases.open!;
    }

    test('is found, opened with its own settings, and browsed', () async {
      final database = await open();
      await database.browser.load();
      expect(database.browser.databases, contains('postgres'));
      await database.editor.run('SELECT 40 + 2');
      expect(database.editor.output!.tables.single.rows, [
        ['42'],
      ]);
    });

    test('is reached at another of its addresses when the first does not answer', () async {
      await runsAt(ssh, ['127.0.0.1', _host!]);
      await open();
    });

    test('is asked again for its address when the connection is made again', () async {
      final database = await open();
      await database.editor.run('SELECT 1');
      ssh.close();
      await ssh.done;
      ssh = await signIn();
      await runsAt(ssh, [_host!]);
      await database.editor.reconnect();
      expect(database.editor.problem, isNull);
      await database.editor.run('SELECT 1');
      expect(database.editor.output!.error, isNull);
    });

    test('says what is wrong when it can not be reached', () async {
      await databases.find();
      await databases.chooseContainer(databases.containers!.single);
      await runsAt(ssh, []);
      await databases.connect(databases.draft!, save: false);
      expect((databases.problem! as DatabaseException).problem, DatabaseProblem.noAddress);

      await write(ssh, '-context', 'tcp://10.0.0.9:2376');
      await databases.find();
      expect((databases.findingProblem! as DockerException).trouble, DockerTrouble.elsewhere);
    });
  });
}
