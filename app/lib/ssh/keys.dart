import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pointycastle/export.dart' as pc;
import 'package:sodium/sodium_sumo.dart';

import 'private_keys.dart';

enum KeyFamily { ed25519, ecdsa, rsa }

enum KeyKind {
  ed25519(KeyFamily.ed25519, 256),
  ecdsa256(KeyFamily.ecdsa, 256),
  ecdsa384(KeyFamily.ecdsa, 384),
  ecdsa521(KeyFamily.ecdsa, 521),
  rsa2048(KeyFamily.rsa, 2048),
  rsa3072(KeyFamily.rsa, 3072),
  rsa4096(KeyFamily.rsa, 4096);

  const KeyKind(this.family, this.bits);
  final KeyFamily family;
  final int bits;
}

Future<String> generateKey(KeyKind kind, SodiumSumo sodium, String comment, {String passphrase = ''}) async {
  if (kind.family == KeyFamily.ed25519) {
    final pair = sodium.crypto.sign.keyPair();
    try {
      final key = OpenSSHEd25519KeyPair(pair.publicKey, pair.secretKey.extractBytes(), comment);
      return await _protected(key, passphrase);
    } finally {
      pair.secretKey.dispose();
    }
  }
  return Isolate.run(
    () => (kind.family == KeyFamily.rsa ? _rsa(kind.bits, comment) : _ecdsa(kind.bits, comment)).toPem(
      passphrase: passphrase,
    ),
  );
}

Future<String> _protected(OpenSSHKeyPair key, String passphrase) =>
    passphrase.isEmpty ? Future.value(key.toPem()) : Isolate.run(() => key.toPem(passphrase: passphrase));

@visibleForTesting
Future<String> generateRsa(int bits, String comment) => Isolate.run(() => _rsa(bits, comment).toPem());

pc.SecureRandom _random() {
  final seed = Random.secure();
  return pc.FortunaRandom()..seed(pc.KeyParameter(Uint8List.fromList(List.generate(32, (_) => seed.nextInt(256)))));
}

OpenSSHKeyPair _ecdsa(int bits, String comment) {
  final curve = 'nistp$bits';
  final generator = pc.ECKeyGenerator()
    ..init(pc.ParametersWithRandom(pc.ECKeyGeneratorParameters(curveNamed(curve)), _random()));
  return ecdsaKeyPair(curve, generator.generateKeyPair().privateKey.d!, comment);
}

OpenSSHKeyPair _rsa(int bits, String comment) {
  final generator = pc.RSAKeyGenerator()
    ..init(pc.ParametersWithRandom(pc.RSAKeyGeneratorParameters(BigInt.from(65537), bits, 64), _random()));
  final private = generator.generateKeyPair().privateKey;
  final p = private.p!;
  final q = private.q!;
  return OpenSSHRsaKeyPair(
    private.modulus!,
    private.publicExponent!,
    private.privateExponent!,
    q.modInverse(p),
    p,
    q,
    comment,
  );
}

class KeyInfo {
  const KeyInfo({
    required this.type,
    required this.bits,
    required this.fingerprint,
    required this.publicKey,
    required this.comment,
  });
  final String type;
  final int bits;
  final String fingerprint;
  final String publicKey;
  final String comment;

  factory KeyInfo.of(OpenSSHKeyPair pair, {String comment = ''}) =>
      KeyInfo._fromBlob(pair.toPublicKey().encode(), comment.isEmpty ? pair.comment?.trim() ?? '' : comment);
  static KeyInfo? ofPublicKey(String line) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 2) return null;
    try {
      return KeyInfo._fromBlob(base64.decode(parts[1]), parts.skip(2).join(' '));
    } catch (_) {
      return null;
    }
  }

  factory KeyInfo._fromBlob(Uint8List blob, String comment) {
    final fields = <Uint8List>[];
    for (var at = 0; at < blob.length;) {
      final length = ByteData.sublistView(blob, at, at + 4).getUint32(0);
      fields.add(Uint8List.sublistView(blob, at + 4, at + 4 + length));
      at += 4 + length;
    }
    final type = ascii.decode(fields.first);
    final digest = pc.SHA256Digest().process(blob);
    final safeComment = comment.replaceAll(RegExp(r'[^A-Za-z0-9@._+-]'), '-');
    return KeyInfo(
      type: type,
      bits: switch (type) {
        'ssh-rsa' => _bitLength(fields[2]),
        'ssh-ed25519' => 256,
        _ => int.tryParse(RegExp(r'\d+$').stringMatch(type) ?? '') ?? 0,
      },
      fingerprint: 'SHA256:${base64.encode(digest).replaceAll('=', '')}',
      publicKey: '$type ${base64.encode(blob)}${safeComment.isEmpty ? '' : ' $safeComment'}',
      comment: safeComment,
    );
  }
}

int _bitLength(Uint8List number) {
  final significant = number.skipWhile((byte) => byte == 0).toList();
  return significant.isEmpty ? 0 : (significant.length - 1) * 8 + significant.first.bitLength;
}

KeyInfo? readKey(String pem, {String? passphrase, String comment = ''}) {
  try {
    return KeyInfo.of(openPrivateKey(pem, passphrase: passphrase), comment: comment);
  } on PrivateKeyException {
    return null;
  }
}

Future<String> exportKey(String pem, {String? passphrase, String newPassphrase = ''}) =>
    Isolate.run(() => openPrivateKey(pem, passphrase: passphrase).toPem(passphrase: newPassphrase));

const _openSshHeader = '-----BEGIN OPENSSH PRIVATE KEY-----';

/// [pem] as the vault keeps it: an OpenSSH file as it is, any other format
/// turned into one without a passphrase, or with [keepPassphrase] still
/// protected by the same one.
Future<String> keyForVault(String pem, {String? passphrase, bool keepPassphrase = false}) async {
  if (pem.contains(_openSshHeader)) return pem.trim();
  return exportKey(
    pem,
    passphrase: passphrase,
    newPassphrase: keepPassphrase && privateKeyIsProtected(pem) ? passphrase ?? '' : '',
  );
}
