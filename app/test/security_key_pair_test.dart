import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/certificates.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/ssh/security_key_pair.dart';

import 'fake_security_keys.dart';
import 'test_secrets.dart';

SecurityKeyPair _withApplication(SecurityKeyPair key, String application) => SecurityKeyPair(
  kind: key.kind,
  publicPart: key.publicPart,
  application: application,
  flags: key.flags,
  keyHandle: key.keyHandle,
  reserved: key.reserved,
  comment: key.comment,
);

void main() {
  for (final kind in SecurityKeyKind.values) {
    test('a ${kind.name} key keeps everything through its file, with and without a passphrase', () async {
      final passphrase = testSecret();
      final key = await FakeSecurityKeys(pin: testCode()).newKey(kind, needsPin: true, comment: 'my key');
      for (final text in [key.toPem(), key.toPem(passphrase: passphrase, rounds: 2)]) {
        final protected = text != key.toPem() && privateKeyIsProtected(text);
        expect(isOnSecurityKey(text), isTrue);
        final read = openPrivateKey(text, passphrase: protected ? passphrase : null) as SecurityKeyPair;
        expect((read.kind, read.application, read.flags, read.comment), (kind, 'ssh:', 0x05, 'my key'));
        expect(read.publicPart, key.publicPart);
        expect(read.keyHandle, key.keyHandle);
        expect((read.needsTouch, read.needsPin), (true, true));
      }
    });

    test('a protected ${kind.name} key says what is wrong with its passphrase', () async {
      final text = (await FakeSecurityKeys().newKey(kind)).toPem(passphrase: testSecret(), rounds: 2);
      Matcher problem(PrivateKeyProblem problem) =>
          throwsA(isA<PrivateKeyException>().having((e) => e.problem, 'problem', problem));
      expect(() => openPrivateKey(text), problem(PrivateKeyProblem.passphraseNeeded));
      expect(() => openPrivateKey(text, passphrase: testSecret()), problem(PrivateKeyProblem.wrongPassphrase));
    });

    test('the public part of a ${kind.name} key is shown like any other', () async {
      final key = await FakeSecurityKeys().newKey(kind, comment: 'me@laptop');
      final info = KeyInfo.of(key);
      expect((info.type, info.bits, info.comment), (kind.type, 256, 'me@laptop'));
      expect(KeyInfo.ofPublicKey(info.publicKey)!.fingerprint, info.fingerprint);
    });
  }

  test('a key made for a web site is refused, so no server can sign in to that site with it', () async {
    final key = await FakeSecurityKeys().newKey(SecurityKeyKind.ed25519);
    expect(
      () => openPrivateKey(_withApplication(key, 'example.com').toPem()),
      throwsA(isA<PrivateKeyException>().having((e) => e.problem, 'problem', PrivateKeyProblem.unsupported)),
    );
    expect(openPrivateKey(_withApplication(key, 'ssh:work').toPem()), isA<SecurityKeyPair>());
  });

  test('an answer with another kind of key is refused', () {
    final p384 = Uint8List.fromList([
      ...List.filled(53, 0),
      ...[0, 2, 9, 9],
      ...[0xa5, 0x01, 0x02, 0x03, 0x38, 0x22, 0x20, 0x02],
      ...List.filled(100, 1),
    ]);
    expect(() => SecurityKeyPair.created(p384, needsPin: false, comment: ''), throwsFormatException);
    expect(
      () => SecurityKeyPair.created(Uint8List.sublistView(p384, 0, 60), needsPin: false, comment: ''),
      throwsRangeError,
    );
  });

  test('ordinary keys are not taken for security keys', () async {
    final rsa = await generateRsa(2048, 'x');
    expect(isOnSecurityKey(rsa), isFalse);
    expect(isOnSecurityKey('hello'), isFalse);
    expect(SSHKeyPair.fromPem(rsa).single, isA<OpenSSHRsaKeyPair>());
  });

  test('a certificate for a key on a security key is matched to it', () async {
    for (final kind in SecurityKeyKind.values) {
      final key = await FakeSecurityKeys().newKey(kind);
      final publicKey = KeyInfo.of(key).publicKey;
      final blob = key.toPublicKey().encode();
      final fields = Uint8List.sublistView(blob, 4 + kind.type.length);
      final type = kind.type.replaceFirst('@', '-cert-v01@');
      final certificate = Uint8List.fromList([
        ...sshString(ascii.encode(type)),
        ...sshString(Uint8List(32)),
        ...fields,
        ...[0, 0, 0, 0, 0, 0, 0, 7],
        ...[0, 0, 0, 1],
        ...sshString(utf8.encode('mine')),
        ...sshString(sshString(utf8.encode('deploy'))),
        ...List.filled(16, 0xff),
      ]);
      final read = readCertificate('$type ${base64.encode(certificate)}')!;
      expect((read.type, read.keyId, read.principals.single), (type, 'mine', 'deploy'));
      expect(certificateMatches(read, publicKey), isTrue);
    }
  });
}
