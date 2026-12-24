import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart' show SSHAlgorithms;
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:tildeck/ssh/host_key_order.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/known_hosts_file.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/host_import.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

String publicKey(String type) => base64.encode([0, 0, 0, type.length, ...type.codeUnits, ...testBytes(32)]);

String fingerprintOf(String key) =>
    'SHA256:${base64.encode(pc.SHA256Digest().process(base64.decode(key))).replaceAll('=', '')}';

String hashed(String name) {
  final salt = base64.encode(testBytes(20));
  final hmac = pc.HMac(pc.SHA1Digest(), 64)..init(pc.KeyParameter(base64.decode(salt)));
  return '|1|$salt|${base64.encode(hmac.process(utf8.encode(name)))}';
}

void main() {
  final ed = publicKey('ssh-ed25519');
  final rsa = publicKey('ssh-rsa');
  final other = publicKey('ssh-ed25519');

  test('servers are read by name, port, and hash, keeping the key a connection asks for first', () {
    final file = KnownHostsFile.parse('''
# comment
web.example.com,10.0.0.1 ssh-rsa $rsa
web.example.com ssh-ed25519 $ed me@laptop
[db.example.com]:2222 ssh-ed25519 $ed
${hashed('git.example.com')} ssh-ed25519 $ed
${hashed('[git.example.com]:2200')} ssh-ed25519 $ed
${hashed('elsewhere.example.com')} ssh-ed25519 $ed
*.lab.example.com ssh-ed25519 $ed
@cert-authority *.example.com ssh-ed25519 $other
@revoked * ssh-ed25519 $other
stolen.example.com ssh-ed25519 $other
old.example.com ssh-dss $rsa
''');
    final mine = [(host: 'Git.example.com', port: 22), (host: 'git.example.com', port: 2200)];
    final keys = {for (final k in file.keysFor(mine)) (k.server.host, k.server.port): (k.type, k.fingerprint)};
    expect(keys, {
      ('web.example.com', 22): ('ssh-ed25519', fingerprintOf(ed)),
      ('10.0.0.1', 22): ('rsa-sha2-512', fingerprintOf(rsa)),
      ('db.example.com', 2222): ('ssh-ed25519', fingerprintOf(ed)),
      ('git.example.com', 22): ('ssh-ed25519', fingerprintOf(ed)),
      ('git.example.com', 2200): ('ssh-ed25519', fingerprintOf(ed)),
    }, reason: 'a revoked key is never trusted');
    expect(file.unrecognizedFor(mine), 2, reason: 'the hashed name of another server, and the pattern');
  });

  test('a key the vault already trusts is never replaced', () async {
    final vault = await newVault([
      KnownHostEntry(
        id: 'k',
        host: 'web.example.com',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: fingerprintOf(other),
      ),
    ]);
    final found = ImportFound(
      knownHosts: KnownHostsFile.parse('web.example.com ssh-ed25519 $ed\ndb.example.com ssh-rsa $rsa\n'),
    );
    expect(newServerKeys(vault, found).map((k) => k.server.host), ['db.example.com']);
    final result = await importFound(
      vault,
      found,
      hosts: {},
      keys: {},
      readKeyFile: (_) async => null,
      defaultUser: 'me',
    );
    expect(result.trustedServers, 1);
    expect(result.unusable, [(name: 'web.example.com', issue: ImportIssue.otherKeyTrusted)]);
    final known = VaultKnownHosts(vault);
    KnownHost presented(String type, String key) => KnownHost(type: type, fingerprint: fingerprintOf(key));
    expect(await known.check('web.example.com', 22, presented('ssh-ed25519', other)), HostKeyStatus.trusted);
    expect(await known.check('web.example.com', 22, presented('ssh-ed25519', ed)), HostKeyStatus.changed);
    expect(
      await known.check('db.example.com', 22, presented('rsa-sha2-256', rsa)),
      HostKeyStatus.trusted,
      reason: 'the same key, whichever signature the server chose',
    );
  });

  test('a server is asked first for the kind of key that is already trusted', () {
    final usual = const SSHAlgorithms().hostkey;
    List<String> order(KnownHost? known) => [for (final type in hostKeysPreferring(known, usual)) type.name];
    expect(order(null), usual.map((t) => t.name));
    expect(order(const KnownHost(type: 'rsa-sha2-512', fingerprint: 'x')).take(3), [
      'rsa-sha2-512',
      'rsa-sha2-256',
      'ssh-ed25519',
    ]);
    expect(order(const KnownHost(type: 'ecdsa-sha2-nistp256', fingerprint: 'x')).first, 'ecdsa-sha2-nistp256');
  });

  final sshHost = Platform.environment['TILDECK_TEST_SSH_HOST'];
  test('a real server answers with the kind of key that is already trusted', skip: sshHost == null, () async {
    final port = int.parse(Platform.environment['TILDECK_TEST_SSH_PORT'] ?? '2222');
    for (final (known, answered) in [
      ('rsa-sha2-512', 'rsa-sha2-512'),
      ('ecdsa-sha2-nistp256', 'ecdsa-sha2-nistp256'),
      ('ssh-ed25519', 'ssh-ed25519'),
    ]) {
      final hosts = MemoryKnownHosts();
      await hosts.trust(sshHost!, port, KnownHost(type: known, fingerprint: 'SHA256:another'));
      final types = <String>[];
      final connecting = SshConnector(knownHosts: hosts).connect(
        ConnectionTarget(host: sshHost, port: port, username: 'nobody', password: testSecret()),
        promptHostKey: ({required target, required presented, required status, previous}) async {
          expect(status, HostKeyStatus.changed);
          types.add(presented.type);
          return false;
        },
      );
      await expectLater(connecting, throwsA(isA<ConnectException>()));
      expect(types, [answered]);
    }
  });
}
