// Keys against the throwaway OpenSSH server of scripts/verify.sh --area app
// (see ssh_integration_test.dart for the environment): a key made here is
// installed with the password, then signs in alone, and OpenSSH's own
// tools read what this client wrote. Skipped without the server, unless
// TILDECK_REQUIRE_SSH_TESTS is set.
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/key_install.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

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

Future<SSHClient> connect({String? pass, String? key}) => SshConnector(knownHosts: MemoryKnownHosts()).connect(
  ConnectionTarget(host: host!, port: port, username: user, password: pass, privateKey: key),
  promptHostKey: trust,
);

Future<String> run(SSHClient client, String command) async => utf8.decode(await client.run(command)).trim();

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('keys', skip: skip, () {
    late VaultCrypto crypto;
    setUpAll(() async {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
      crypto = await VaultCrypto.load();
    });

    for (final kind in KeyKind.values) {
      test(
        'a new ${kind.name} key is installed with the password, then signs in alone',
        () async {
          final pem = await generateKey(kind, crypto.sodium, 'tildeck-integration');
          final info = readKey(pem, comment: 'tildeck-integration')!;

          // Before: the key alone is refused.
          await expectLater(
            connect(key: pem),
            throwsA(isA<ConnectException>().having((e) => e.problem, 'problem', ConnectProblem.authFailed)),
          );

          final admin = await connect(pass: password);
          addTearDown(admin.close);
          expect(await installKey(admin, info.publicKey), KeyInstallResult.added);
          expect(await installKey(admin, info.publicKey), KeyInstallResult.alreadyThere);
          final blob = info.publicKey.split(' ')[1];
          expect(await run(admin, 'grep -c "$blob" ~/.ssh/authorized_keys'), '1', reason: 'installed once');

          final byKey = await connect(key: pem);
          addTearDown(byKey.close);
          expect(await run(byKey, 'echo signed-in-with-the-new-key'), 'signed-in-with-the-new-key');

          // OpenSSH agrees on the fingerprint.
          final keygen = await run(admin, "echo '${info.publicKey}' > /tmp/k.pub && ssh-keygen -lf /tmp/k.pub");
          expect(keygen, contains(info.fingerprint));
        },
        timeout: const Timeout(Duration(minutes: 3)),
      );
    }

    test('an exported key with a passphrase opens with ssh-keygen', () async {
      final pem = await generateKey(KeyKind.ed25519, crypto.sodium, 'tildeck-export');
      final info = readKey(pem, comment: 'tildeck-export')!;
      final passphrase = testSecret();
      final file = await exportKey(pem, newPassphrase: passphrase);
      final admin = await connect(pass: password);
      addTearDown(admin.close);
      final b64 = base64.encode(utf8.encode(file));
      final opened = await run(
        admin,
        'echo $b64 | base64 -d > /tmp/exported && chmod 600 /tmp/exported && '
        "ssh-keygen -y -P '$passphrase' -f /tmp/exported",
      );
      expect(opened.split(' ').take(2).join(' '), info.publicKey.split(' ').take(2).join(' '));
      final refused = await run(admin, 'ssh-keygen -y -P wrong -f /tmp/exported 2>&1; echo exit:\$?');
      expect(refused, isNot(contains(info.publicKey.split(' ')[1])));
      expect(refused, isNot(endsWith('exit:0')));
    });

    test('a key is added on a line of its own, with the modes sshd wants, to the usual file and to another', () async {
      final info = readKey(await generateKey(KeyKind.ed25519, crypto.sodium, 'lines'))!;
      final other = readKey(await generateKey(KeyKind.ed25519, crypto.sodium, 'other'))!;
      final admin = await connect(pass: password);
      addTearDown(admin.close);
      addTearDown(() => run(admin, 'rm -rf ~/keys-home ~/keys-dir'));

      await run(
        admin,
        "mkdir -p ~/keys-home/.ssh && cd ~/keys-home/.ssh && printf '# ${info.publicKey}' > authorized_keys && chmod 777 .",
      );
      final script = base64.encode(utf8.encode(posixScript(info.publicKey)));
      expect(
        await run(admin, 'echo $script | base64 -d | HOME=~/keys-home sh -s'),
        'tildeck-key-added',
        reason: 'a comment is not the key',
      );
      expect(await run(admin, 'tail -n 1 ~/keys-home/.ssh/authorized_keys'), info.publicKey);
      expect(await run(admin, 'stat -c %a ~/keys-home/.ssh ~/keys-home/.ssh/authorized_keys'), '700\n600');

      expect(await installKey(admin, info.publicKey, path: "~/keys-dir/it's mine"), KeyInstallResult.added);
      expect(await installKey(admin, other.publicKey, path: "~/keys-dir/it's mine"), KeyInstallResult.added);
      expect(await run(admin, 'cat ~/keys-dir/*'), '${info.publicKey}\n${other.publicKey}');
      await expectLater(
        installKey(admin, info.publicKey, path: '/proc/nowhere/keys'),
        throwsA(isA<KeyInstallException>().having((e) => e.detail, 'detail', isNotEmpty)),
      );
    });

    test('only the key itself says whether the server takes it', () async {
      final pem = await generateKey(KeyKind.ed25519, crypto.sodium, 'check');
      final connector = SshConnector(knownHosts: MemoryKnownHosts())
        ..askLogin = ({required target, required name, required instruction, required prompts}) async =>
            fail('the user is asked nothing');
      final target = ConnectionTarget(host: host!, port: port, username: user, privateKey: pem);
      expect(await connector.acceptsKey(target, promptHostKey: trust), isFalse);
      final admin = await connect(pass: password);
      addTearDown(admin.close);
      await installKey(admin, readKey(pem)!.publicKey);
      expect(await connector.acceptsKey(target, promptHostKey: trust), isTrue);
    });

    final passphrase = testSecret();
    for (final (name, options) in [
      ('PKCS#1', "-t rsa -b 2048 -m PEM -N ''"),
      ('PKCS#1 with a passphrase', '-t rsa -b 2048 -m PEM -N $passphrase'),
      ('PKCS#8 RSA', "-t rsa -b 2048 -m PKCS8 -N ''"),
      ('PKCS#8 RSA with a passphrase', '-t rsa -b 2048 -m PKCS8 -N $passphrase'),
      ('SEC1 P-256', "-t ecdsa -b 256 -m PEM -N ''"),
      ('SEC1 P-384 with a passphrase', '-t ecdsa -b 384 -m PEM -N $passphrase'),
      ('PKCS#8 P-521 with a passphrase', '-t ecdsa -b 521 -m PKCS8 -N $passphrase'),
      ('OpenSSH P-521 with a passphrase', '-t ecdsa -b 521 -N $passphrase'),
    ]) {
      test('a $name file from ssh-keygen is read, kept as OpenSSH, and is the same key', () async {
        final admin = await connect(pass: password);
        addTearDown(admin.close);
        final text = await run(
          admin,
          'rm -f /tmp/format /tmp/format.pub; ssh-keygen -q $options -C someone@laptop -f /tmp/format && cat /tmp/format',
        );
        final publicKey = await run(admin, 'cat /tmp/format.pub; rm -f /tmp/format /tmp/format.pub');
        final protected = name.contains('passphrase');
        String blob(String line) => line.split(' ')[1];

        expect(privateKeyIsProtected(text), protected);
        if (protected) {
          expect(
            () => openPrivateKey(text, passphrase: 'wrong'),
            throwsA(isA<PrivateKeyException>().having((e) => e.problem, 'problem', PrivateKeyProblem.wrongPassphrase)),
          );
        }
        expect(blob(readKey(text, passphrase: passphrase)!.publicKey), blob(publicKey));

        final kept = await keyForVault(text, passphrase: passphrase, keepPassphrase: true);
        expect(kept, startsWith('-----BEGIN OPENSSH PRIVATE KEY-----'));
        expect(privateKeyIsProtected(kept), protected);
        final info = readKey(kept, passphrase: passphrase)!;
        expect(blob(info.publicKey), blob(publicKey));
        expect('${info.type} ${info.bits}', publicKeyKinds[options.split(' ').take(4).join(' ')]);

        final opened = await run(
          admin,
          "echo ${base64.encode(utf8.encode('$kept\n'))} | base64 -d > /tmp/kept; chmod 600 /tmp/kept; "
          "ssh-keygen -y -P '${protected ? passphrase : ''}' -f /tmp/kept; rm -f /tmp/kept",
        );
        expect(blob(opened), blob(publicKey), reason: 'ssh-keygen opens what the vault keeps');
      });
    }
  });
}

const publicKeyKinds = {
  '-t rsa -b 2048': 'ssh-rsa 2048',
  '-t ecdsa -b 256': 'ecdsa-sha2-nistp256 256',
  '-t ecdsa -b 384': 'ecdsa-sha2-nistp384 384',
  '-t ecdsa -b 521': 'ecdsa-sha2-nistp521 521',
};
