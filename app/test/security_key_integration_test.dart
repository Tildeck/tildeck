import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/key_install.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/ssh/security_key_pair.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';

import 'agent_integration_test.dart' show onward, runInShell;
import 'fake_security_keys.dart';
import 'test_secrets.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('a FIDO2 security key', skip: skip, () {
    late FakeSecurityKeys keys;
    late SshConnector connector;
    late SSHClient admin;
    late List<SignRequest> asked;

    ConnectionTarget to(
      SecurityKeyPair? key, {
      String? pass,
      String? certificate,
      ConnectionTarget? jump,
      List<({String privateKey, String? passphrase})>? agentKeys,
    }) => ConnectionTarget(
      host: host!,
      port: port,
      username: user,
      password: pass,
      privateKey: key?.toPem(),
      certificate: certificate,
      jump: jump,
      agentKeys: agentKeys,
    );

    Future<SSHClient> connect(ConnectionTarget target, {ConnectionLog? log, bool askUser = true}) => connector.connect(
      target,
      promptHostKey: ({required target, required presented, required status, previous}) async => true,
      log: log,
      askUser: askUser,
    );

    Future<String> run(String command) async => utf8.decode(await admin.run(command)).trim();

    Future<void> allow(SecurityKeyPair key, {String options = ''}) =>
        run("echo '$options ${KeyInfo.of(key).publicKey}' >> ~/.ssh/authorized_keys");

    Matcher failsWith(ConnectProblem problem, {bool? repeatable}) => throwsA(
      isA<ConnectException>()
          .having((e) => e.problem, 'problem', problem)
          .having((e) => e.repeatable, 'repeatable', repeatable ?? anything),
    );

    setUpAll(() {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
    });
    setUp(() async {
      keys = FakeSecurityKeys();
      asked = [];
      connector = SshConnector(knownHosts: MemoryKnownHosts())
        ..useSecurityKey = (key, request) {
          asked.add(request);
          return keys.use(key, request);
        };
      admin = await connect(to(null, pass: password));
      addTearDown(admin.close);
    });

    for (final kind in SecurityKeyKind.values) {
      test('${kind.name}: a touch signs in, and only after the server took the key', () async {
        final key = await keys.newKey(kind);
        await expectLater(connect(to(key)), failsWith(ConnectProblem.authFailed));
        expect(asked, isEmpty);

        await installKey(admin, KeyInfo.of(key).publicKey);
        expect(await connector.acceptsKey(to(key), promptHostKey: _trust), isTrue);
        expect(asked, isEmpty);

        final log = ConnectionLog();
        final client = await connect(to(key), log: log);
        addTearDown(client.close);
        expect(utf8.decode(await client.run('echo in')), 'in\n');
        expect(asked.single.server, contains(host!));
        expect(asked.single.forwarded, isFalse);
        expect(log.entries.map((entry) => entry.step), containsAllInOrder([LogStep.tryKey, LogStep.confirmKey]));
        expect(droppedConnection(client).repeatable, isFalse);
      });

      test('${kind.name}: a server that wants the PIN gets it only from a key made with one', () async {
        keys.pin = testCode();
        final plain = await keys.newKey(kind);
        final verified = await keys.newKey(kind, needsPin: true);
        await allow(plain, options: 'verify-required');
        await allow(verified, options: 'verify-required');
        await expectLater(connect(to(plain)), failsWith(ConnectProblem.authFailed));
        (await connect(to(verified))).close();
      });

      test('${kind.name}: a key made without a touch signs in where the server allows that', () async {
        final key = await keys.newKey(kind, needsTouch: false);
        await allow(key, options: 'no-touch-required');
        (await connect(to(key))).close();
      });

      test('${kind.name}: signs in with a certificate', () async {
        final key = await keys.newKey(kind);
        final certificate = await run(
          "echo '${KeyInfo.of(key).publicKey}' > /tmp/sk.pub && rm -f /tmp/sk-cert.pub && "
          'ssh-keygen -q -s /tmp/ca -I tildeck-sk -n $user /tmp/sk.pub && cat /tmp/sk-cert.pub',
        );
        (await connect(to(key, certificate: certificate))).close();
        expect(asked, hasLength(1));
      });

      test('${kind.name}: ssh-keygen reads our file, and we read the one it protects', () async {
        final key = await keys.newKey(kind, comment: 'ours');
        final info = KeyInfo.of(key);
        final passphrase = testSecret();
        const file = '/tmp/sk-file';
        await run("rm -f $file && umask 077 && printf %s '${key.toPem()}' > $file");
        expect(await run('ssh-keygen -y -f $file'), info.publicKey);
        expect(await run('ssh-keygen -l -f $file'), allOf(contains(info.fingerprint), contains('ours')));
        await run("ssh-keygen -q -p -P '' -N '$passphrase' -f $file");
        final theirs = openPrivateKey(await run('cat $file'), passphrase: passphrase) as SecurityKeyPair;
        await run('rm -f $file');
        expect([theirs.keyHandle, theirs.publicPart], [key.keyHandle, key.publicPart]);
        expect((theirs.flags, theirs.application, theirs.comment), (0x01, 'ssh:', 'ours'));

        await run("umask 077 && printf %s '${key.toPem(passphrase: passphrase)}' > $file");
        expect(await run("ssh-keygen -y -P '$passphrase' -f $file"), info.publicKey);
        await run('rm -f $file');
      });

      test('${kind.name}: the server signs in onward with it, after we agree', () async {
        final key = await keys.newKey(kind);
        await allow(key);
        final client = await connect(
          to(null, pass: password, agentKeys: [(privateKey: key.toPem(), passphrase: null)]),
        );
        addTearDown(client.close);
        expect(await runInShell(client, onward), contains('signed-in-onward'));
        expect((asked.single.forwarded, asked.single.server.contains(host!)), (true, true));

        connector.useSecurityKey = (key, request) async => throw const SignerException(ConnectProblem.keyNotConfirmed);
        expect(await runInShell(client, onward), isNot(contains('signed-in-onward')));
      });
    }

    test('a touch refused or missed ends the attempt, and nothing repeats it', () async {
      final key = await keys.newKey(SecurityKeyKind.ed25519);
      await allow(key);
      connector.useSecurityKey = (key, request) async => throw const SignerException(ConnectProblem.keyNotConfirmed);
      await expectLater(connect(to(key)), failsWith(ConnectProblem.keyNotConfirmed, repeatable: false));
      await expectLater(
        connect(to(null, pass: password, jump: to(key))),
        failsWith(ConnectProblem.keyNotConfirmed, repeatable: false),
      );
    });

    test(
      'through a jump host, each server is named',
      () async {
        final key = await keys.newKey(SecurityKeyKind.ed25519);
        await allow(key);
        final jump = ConnectionTarget(host: '$host.', port: port, username: user, privateKey: key.toPem());
        (await connect(to(key, jump: jump))).close();
        expect([for (final request in asked) request.server], [jump.label, to(key).label]);
      },
      skip: InternetAddress.tryParse(host ?? '') == null ? null : 'the server has no name',
    );

    test('unattended, it is left alone: a saved password signs in, and nothing else is tried', () async {
      final key = await keys.newKey(SecurityKeyKind.ed25519);
      await allow(key);
      (await connect(to(key, pass: password), askUser: false)).close();
      await expectLater(connect(to(key), askUser: false), failsWith(ConnectProblem.keyNotConfirmed, repeatable: false));
      expect(asked, isEmpty);
    });
  });
}

Future<bool> _trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;
