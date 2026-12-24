import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/key_install.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'generated_keys.dart';
import 'test_secrets.dart';

void main() {
  late VaultCrypto crypto;
  setUpAll(() async => crypto = await VaultCrypto.load());

  test('an Ed25519 key reads back with its type, fingerprint, and public key line', () async {
    final pem = await generateKey(KeyKind.ed25519, crypto.sodium, 'laptop');
    expect(pem.startsWith('-----BEGIN OPENSSH PRIVATE KEY-----'), isTrue, reason: 'OpenSSH form');
    final info = readKey(pem, comment: "Shlomi's laptop")!;
    expect(info.type, 'ssh-ed25519');
    expect(info.fingerprint, matches(RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$')));
    expect(info.publicKey, startsWith('ssh-ed25519 AAAAC3NzaC1lZDI1NTE5'));
    expect(info.publicKey, endsWith(' Shlomi-s-laptop'), reason: 'the comment needs no quoting');
    expect(await generateKey(KeyKind.ed25519, crypto.sodium, 'x') == pem, isFalse, reason: 'every key is new');
  });

  test('an RSA key', () async {
    final pem = await generateRsa(1024, 'old-server');
    final info = readKey(pem)!;
    expect(info.type, 'ssh-rsa');
    expect(info.publicKey, startsWith('ssh-rsa AAAAB3NzaC1yc2E'));
  });

  test('an exported key with a passphrase opens only with it, and is the same key', () async {
    final pem = await generateKey(KeyKind.ed25519, crypto.sodium, 'k');
    final fingerprint = readKey(pem)!.fingerprint;
    final passphrase = testSecret();
    final protected = await exportKey(pem, newPassphrase: passphrase);
    expect(protected == pem, isFalse, reason: 'the exported key is encrypted');
    expect(readKey(protected), isNull);
    expect(readKey(protected, passphrase: 'wrong'), isNull);
    expect(readKey(protected, passphrase: passphrase)!.fingerprint, fingerprint);
    // Exported without one, a protected key comes out open.
    expect(readKey(await exportKey(protected, passphrase: passphrase))!.fingerprint, fingerprint);
  });

  test('what is not a key is not read', () {
    expect(readKey(''), isNull);
    expect(readKey('ssh-ed25519 AAAA public only'), isNull);
  });

  test('each kind of key is made, protected with a passphrase, and says its type and size', () async {
    final passphrase = testSecret();
    for (final (kind, type, bits) in [
      (KeyKind.ed25519, 'ssh-ed25519', 256),
      (KeyKind.ecdsa256, 'ecdsa-sha2-nistp256', 256),
      (KeyKind.ecdsa521, 'ecdsa-sha2-nistp521', 521),
      (KeyKind.rsa2048, 'ssh-rsa', 2048),
    ]) {
      final pem = await generateKey(kind, crypto.sodium, 'me@laptop', passphrase: passphrase);
      expect(readKey(pem), isNull, reason: 'protected');
      final info = readKey(pem, passphrase: passphrase)!;
      expect((info.type, info.bits, info.comment), (type, bits, 'me@laptop'));
      final fromLine = KeyInfo.ofPublicKey(info.publicKey)!;
      expect((fromLine.type, fromLine.bits, fromLine.fingerprint), (type, bits, info.fingerprint));
    }
  });

  test('an Ed25519 key in a PKCS#8 file, as openssl writes it', () async {
    final pem = await generateKey(KeyKind.ed25519, crypto.sodium, 'k');
    final seed = (openPrivateKey(pem) as OpenSSHEd25519KeyPair).privateKey.sublist(0, 32);
    expect(readKey(openSslEd25519Key(seed))!.fingerprint, readKey(pem)!.fingerprint);
  });

  test('what a file is instead of a private key', () {
    PrivateKeyProblem problem(String text) {
      try {
        openPrivateKey(text);
      } on PrivateKeyException catch (e) {
        return e.problem;
      }
      fail('it was read');
    }

    expect(problem('hello'), PrivateKeyProblem.notAKey);
    expect(problem('ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB me'), PrivateKeyProblem.publicKey);
    expect(problem('-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----'), PrivateKeyProblem.publicKey);
    expect(
      problem('-----BEGIN DSA PRIVATE KEY-----\nAAAA\n-----END DSA PRIVATE KEY-----'),
      PrivateKeyProblem.unsupported,
    );
    for (final type in ['sk-ssh-ed25519@openssh.com', 'sk-ecdsa-sha2-nistp256@openssh.com']) {
      final content = base64.encode(utf8.encode('openssh-key-v1\x00 none none $type'));
      expect(
        problem('-----BEGIN OPENSSH PRIVATE KEY-----\n$content\n-----END OPENSSH PRIVATE KEY-----'),
        PrivateKeyProblem.onSecurityKey,
      );
    }
  });

  test('installing refuses a line that could break out of the quotes', () {
    expect(() => posixScript("ssh-ed25519 AAAA x'; rm -rf ~; '"), throwsArgumentError);
    expect(() => windowsScript("ssh-ed25519 AAAA x'; exit; '"), throwsArgumentError);
    expect(posixScript('ssh-ed25519 AAAA me', "/a'b"), contains(r"file='/a'\''b'"));
  });
}
