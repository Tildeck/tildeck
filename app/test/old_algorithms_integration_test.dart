import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/key_install.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];

Future<bool> trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

Future<String> run(SSHClient client, String command) async => utf8.decode(await client.run(command)).trim();

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('a server with only old algorithms', skip: skip, () {
    const oldPort = 2297;
    late SSHClient admin;
    late String key;
    final server = ConnectionTarget(host: host ?? '', port: port, username: user, password: password);

    setUpAll(() async {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
      admin = await SshConnector(knownHosts: MemoryKnownHosts()).connect(server, promptHostKey: trust);
      key = await generateRsa(2048, 'old-device');
      await installKey(admin, readKey(key)!.publicKey);
      final started = await run(
        admin,
        "rm -f /tmp/old_host /tmp/old_host.pub; ssh-keygen -q -t rsa -b 2048 -N '' -f /tmp/old_host; "
        r'$(ls /usr/sbin/sshd* | head -n 1)'
        ' -f /dev/null -h /tmp/old_host -p $oldPort -o ListenAddress=127.0.0.1 -o PidFile=/tmp/old_pid '
        '-o KexAlgorithms=diffie-hellman-group14-sha1 -o HostKeyAlgorithms=ssh-rsa -o Ciphers=aes128-cbc '
        '-o MACs=hmac-sha1 -o PubkeyAcceptedAlgorithms=ssh-rsa -o UsePAM=no -o StrictModes=no',
      );
      expect(started, isEmpty);
    });
    tearDownAll(() async {
      await run(admin, r'kill $(cat /tmp/old_pid); rm -f /tmp/old_host /tmp/old_host.pub');
      admin.close();
    });

    ConnectionTarget old({required bool allow}) => ConnectionTarget(
      host: '127.0.0.1',
      port: oldPort,
      username: user,
      privateKey: key,
      jump: server,
      allowOldAlgorithms: allow,
    );

    test('is refused by default, with the reason in words', () async {
      final log = ConnectionLog();
      await expectLater(
        SshConnector(knownHosts: MemoryKnownHosts()).connect(old(allow: false), promptHostKey: trust, log: log),
        throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', ConnectProblem.noCommonAlgorithm)),
      );
      expect(log.entries.last.step, LogStep.failed);
      expect(log.entries.last.detail, startsWith('No matching'));
    });

    test('connects when the host allows them, and the log names what was agreed', () async {
      final log = ConnectionLog();
      final client = await SshConnector(
        knownHosts: MemoryKnownHosts(),
      ).connect(old(allow: true), promptHostKey: trust, log: log);
      addTearDown(client.close);
      expect(await run(client, 'echo old-device-works'), 'old-device-works');
      final steps = {
        for (final e in log.entries)
          if (e.server == old(allow: true).label) e.step: e.detail,
      };
      expect(steps[LogStep.keyExchange], 'diffie-hellman-group14-sha1');
      expect(steps[LogStep.hostKeyAlgorithm], 'ssh-rsa');
      expect(steps[LogStep.cipher], 'aes128-cbc');
      expect(steps[LogStep.integrity], 'hmac-sha1');
      expect(steps[LogStep.throughJump], server.label);
      expect(steps.keys, contains(LogStep.refused), reason: 'the SHA-2 signature came first');
      expect(steps[LogStep.tryKey], startsWith('ssh-rsa SHA256:'));
      expect(steps.keys, contains(LogStep.signedIn));
    });
  });
}
