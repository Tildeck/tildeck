import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:pinenacl/ed25519.dart' as nacl;
import 'package:pointycastle/export.dart' as pc;

import 'ppk.dart';
import 'security_key_pair.dart';

enum PrivateKeyProblem { notAKey, publicKey, passphraseNeeded, wrongPassphrase, unsupported }

class PrivateKeyException implements Exception {
  const PrivateKeyException(this.problem);
  final PrivateKeyProblem problem;

  @override
  String toString() => 'PrivateKeyException(${problem.name})';
}

OpenSSHKeyPair openPrivateKey(String text, {String? passphrase}) {
  final given = (passphrase?.isEmpty ?? true) ? null : passphrase;
  try {
    if (looksLikePpk(text)) return SSHKeyPair.fromPem(ppkToOpenSsh(text, passphrase: given)).first as OpenSSHKeyPair;
    final pem = _privatePem(text);
    return switch (pem.type) {
      'OPENSSH PRIVATE KEY' => _openSsh(pem, given),
      'PRIVATE KEY' => _pkcs8(pem.content),
      'ENCRYPTED PRIVATE KEY' => _encryptedPkcs8(pem.content, given),
      'RSA PRIVATE KEY' => _pkcs1(_legacyContent(pem, given)),
      'EC PRIVATE KEY' => _sec1(_legacyContent(pem, given)),
      _ => throw const PrivateKeyException(PrivateKeyProblem.unsupported),
    };
  } on PrivateKeyException {
    rethrow;
  } on PpkException catch (e) {
    throw PrivateKeyException(switch (e.problem) {
      PpkProblem.malformed => PrivateKeyProblem.notAKey,
      PpkProblem.passphraseNeeded => PrivateKeyProblem.passphraseNeeded,
      PpkProblem.wrongPassphrase => PrivateKeyProblem.wrongPassphrase,
      PpkProblem.unsupported => PrivateKeyProblem.unsupported,
    });
  } on UnsupportedError {
    throw const PrivateKeyException(PrivateKeyProblem.unsupported);
  } catch (_) {
    throw const PrivateKeyException(PrivateKeyProblem.notAKey);
  }
}

Future<OpenSSHKeyPair> openPrivateKeyInBackground(String text, {String? passphrase}) =>
    Isolate.run(() => openPrivateKey(text, passphrase: passphrase));

bool privateKeyIsProtected(String text) {
  try {
    openPrivateKey(text);
    return false;
  } on PrivateKeyException catch (e) {
    return e.problem == PrivateKeyProblem.passphraseNeeded;
  }
}

final _privateBlock = RegExp(r'-----BEGIN ([A-Z0-9 ]*PRIVATE KEY)-----([\s\S]*?)-----END \1-----');
final _publicLine = RegExp(
  r'^\s*(ssh-(rsa|ed25519|dss)|ecdsa-sha2-\S+|sk-\S+) AAAA|-----BEGIN [A-Z0-9 ]*PUBLIC KEY-----',
);

SSHPem _privatePem(String text) {
  final block = _privateBlock.firstMatch(text);
  if (block == null) {
    throw PrivateKeyException(_publicLine.hasMatch(text) ? PrivateKeyProblem.publicKey : PrivateKeyProblem.notAKey);
  }
  final headers = <String, String>{};
  final body = StringBuffer();
  for (final raw in const LineSplitter().convert(block[2]!)) {
    final line = raw.trim();
    final colon = line.indexOf(':');
    if (colon > 0) {
      headers[line.substring(0, colon).trim()] = line.substring(colon + 1).trim();
    } else {
      body.write(line);
    }
  }
  return SSHPem(block[1]!, headers, base64.decode(body.toString()));
}

bool isOnSecurityKey(String text) {
  try {
    return _onSecurityKey(OpenSSHKeyPairs.decode(_privatePem(text).content));
  } catch (_) {
    return false;
  }
}

bool _onSecurityKey(OpenSSHKeyPairs pairs) => SecurityKeyKind.ofPublicKey(pairs.publicKeys.first) != null;

OpenSSHKeyPair _openSsh(SSHPem pem, String? passphrase) {
  final pairs = OpenSSHKeyPairs.decode(pem.content);
  if (pairs.isEncrypted && passphrase == null) throw const PrivateKeyException(PrivateKeyProblem.passphraseNeeded);
  try {
    if (_onSecurityKey(pairs)) return SecurityKeyPair.read(pairs, passphrase);
    return pairs.getPrivateKeys(pairs.isEncrypted ? passphrase : null).first as OpenSSHKeyPair;
  } on SSHKeyDecryptError {
    throw PrivateKeyException(pairs.isEncrypted ? PrivateKeyProblem.wrongPassphrase : PrivateKeyProblem.notAKey);
  }
}

Uint8List _legacyContent(SSHPem pem, String? passphrase) {
  final dek = pem.headers['DEK-Info'];
  if (dek == null) return pem.content;
  if (passphrase == null) throw const PrivateKeyException(PrivateKeyProblem.passphraseNeeded);
  final [name, ivHex] = dek.split(',');
  final iv = _hex(ivHex.trim());
  final cipher = switch (name.trim().toUpperCase()) {
    'AES-128-CBC' => (16, pc.AESEngine()),
    'AES-192-CBC' => (24, pc.AESEngine()),
    'AES-256-CBC' => (32, pc.AESEngine()),
    'DES-EDE3-CBC' => (24, pc.DESedeEngine()),
    _ => throw const PrivateKeyException(PrivateKeyProblem.unsupported),
  };
  final (keySize, engine) = cipher;
  final material = [...utf8.encode(passphrase), ...iv.take(8)];
  final key = <int>[];
  var block = <int>[];
  while (key.length < keySize) {
    block = pc.MD5Digest().process(Uint8List.fromList([...block, ...material]));
    key.addAll(block);
  }
  return _openedDer(engine, Uint8List.fromList(key.sublist(0, keySize)), iv, pem.content);
}

Uint8List _openedDer(pc.BlockCipher engine, Uint8List key, Uint8List iv, Uint8List data) {
  const wrong = PrivateKeyException(PrivateKeyProblem.wrongPassphrase);
  final cipher = pc.PaddedBlockCipherImpl(pc.PKCS7Padding(), pc.CBCBlockCipher(engine))
    ..init(
      false,
      pc.PaddedBlockCipherParameters<pc.CipherParameters, pc.CipherParameters>(
        pc.ParametersWithIV(pc.KeyParameter(key), iv),
        null,
      ),
    );
  try {
    final plain = cipher.process(data);
    final der = _Der(plain);
    der.sequence();
    if (!der.done) throw wrong;
    return plain;
  } catch (_) {
    throw wrong;
  }
}

const _rsaOid = '1.2.840.113549.1.1.1';
const _ecOid = '1.2.840.10045.2.1';
const _ed25519Oid = '1.3.101.112';
const _pbes2Oid = '1.2.840.113549.1.5.13';
const _pbkdf2Oid = '1.2.840.113549.1.5.12';

const _curves = {'1.2.840.10045.3.1.7': 'nistp256', '1.3.132.0.34': 'nistp384', '1.3.132.0.35': 'nistp521'};

OpenSSHKeyPair _pkcs8(Uint8List der) {
  final info = _Der(der).sequence();
  info.integer();
  final algorithm = info.sequence();
  final kind = algorithm.oid();
  final key = info.octets();
  switch (kind) {
    case _rsaOid:
      return _pkcs1(key);
    case _ecOid:
      return _sec1(key, curve: _curves[algorithm.oid()] ?? (throw UnsupportedError('curve')));
    case _ed25519Oid:
      final pair = nacl.SigningKey.fromSeed(_Der(key).octets());
      return OpenSSHEd25519KeyPair(pair.verifyKey.asTypedList, pair.asTypedList, '');
    default:
      throw UnsupportedError('key type $kind');
  }
}

OpenSSHKeyPair _encryptedPkcs8(Uint8List der, String? passphrase) {
  if (passphrase == null) throw const PrivateKeyException(PrivateKeyProblem.passphraseNeeded);
  final info = _Der(der).sequence();
  final scheme = info.sequence();
  if (scheme.oid() != _pbes2Oid) throw UnsupportedError('encryption scheme');
  final data = info.octets();
  final parameters = scheme.sequence();

  final derivation = parameters.sequence();
  if (derivation.oid() != _pbkdf2Oid) throw UnsupportedError('key derivation');
  final kdf = derivation.sequence();
  final salt = kdf.octets();
  final iterations = kdf.integer().toInt();
  var prf = '1.2.840.113549.2.7';
  while (!kdf.done) {
    kdf.nextIsSequence ? prf = kdf.sequence().oid() : kdf.integer();
  }
  final (digest, digestBlock) = switch (prf) {
    '1.2.840.113549.2.7' => (pc.SHA1Digest() as pc.Digest, 64),
    '1.2.840.113549.2.9' => (pc.SHA256Digest(), 64),
    '1.2.840.113549.2.10' => (pc.SHA384Digest(), 128),
    '1.2.840.113549.2.11' => (pc.SHA512Digest(), 128),
    _ => throw UnsupportedError('PBKDF2 digest $prf'),
  };

  final encryption = parameters.sequence();
  final keySize = switch (encryption.oid()) {
    '2.16.840.1.101.3.4.1.2' => 16,
    '2.16.840.1.101.3.4.1.22' => 24,
    '2.16.840.1.101.3.4.1.42' => 32,
    final other => throw UnsupportedError('cipher $other'),
  };
  final key = (pc.PBKDF2KeyDerivator(
    pc.HMac(digest, digestBlock),
  )..init(pc.Pbkdf2Parameters(salt, iterations, keySize))).process(Uint8List.fromList(utf8.encode(passphrase)));
  return _pkcs8(_openedDer(pc.AESEngine(), key, encryption.octets(), data));
}

OpenSSHKeyPair _pkcs1(Uint8List der) {
  final key = RsaPrivateKey.decode(der);
  return OpenSSHRsaKeyPair(key.n, key.e, key.d, key.coefficient, key.p, key.q, '');
}

OpenSSHKeyPair _sec1(Uint8List der, {String? curve}) {
  final key = _Der(der).sequence();
  key.integer();
  final d = _unsigned(key.octets());
  final named = key.done ? null : key.contextOid(0);
  return ecdsaKeyPair(curve ?? _curves[named] ?? (throw UnsupportedError('curve')), d, '');
}

pc.ECDomainParameters curveNamed(String id) => switch (id) {
  'nistp256' => pc.ECCurve_secp256r1(),
  'nistp384' => pc.ECCurve_secp384r1(),
  'nistp521' => pc.ECCurve_secp521r1(),
  _ => throw UnsupportedError('curve $id'),
};

OpenSSHEcdsaKeyPair ecdsaKeyPair(String curveId, BigInt d, String comment) =>
    OpenSSHEcdsaKeyPair(curveId, (curveNamed(curveId).G * d)!.getEncoded(false), d, comment);

Uint8List sshString(Uint8List bytes) =>
    (BytesBuilder()
          ..add(Uint8List(4)..buffer.asByteData().setUint32(0, bytes.length))
          ..add(bytes))
        .takeBytes();

Uint8List sshKeyBlob(Uint8List subjectPublicKeyInfo) {
  final info = _Der(subjectPublicKeyInfo).sequence();
  final algorithm = info.sequence();
  final kind = algorithm.oid();
  final key = info.bitString();
  final fields = BytesBuilder();
  switch (kind) {
    case _ecOid:
      final curve = _curves[algorithm.oid()] ?? (throw const FormatException('unknown curve'));
      fields
        ..add(sshString(ascii.encode('ecdsa-sha2-$curve')))
        ..add(sshString(ascii.encode(curve)))
        ..add(sshString(key));
    case _rsaOid:
      final numbers = _Der(key).sequence();
      final modulus = numbers.signedInteger();
      fields
        ..add(sshString(ascii.encode('ssh-rsa')))
        ..add(sshString(numbers.signedInteger()))
        ..add(sshString(modulus));
    default:
      throw const FormatException('unknown public key');
  }
  return fields.takeBytes();
}

Uint8List sshSignature(String keyType, Uint8List platformSignature) {
  if (keyType == 'ssh-rsa') {
    return Uint8List.fromList([...sshString(ascii.encode('rsa-sha2-256')), ...sshString(platformSignature)]);
  }
  return Uint8List.fromList([...sshString(ascii.encode(keyType)), ...sshString(sshEcdsaNumbers(platformSignature))]);
}

Uint8List sshEcdsaNumbers(Uint8List derSignature) {
  final numbers = _Der(derSignature).sequence();
  return Uint8List.fromList([...sshString(numbers.signedInteger()), ...sshString(numbers.signedInteger())]);
}

Uint8List _hex(String text) =>
    Uint8List.fromList([for (var i = 0; i + 1 < text.length; i += 2) int.parse(text.substring(i, i + 2), radix: 16)]);

class _Der {
  _Der(this._bytes);

  final Uint8List _bytes;
  var _at = 0;

  bool get done => _at >= _bytes.length;
  bool get nextIsSequence => !done && _bytes[_at] == 0x30;

  Uint8List _take(int tag) {
    if (done || _bytes[_at] != tag) throw const FormatException('unexpected DER');
    var length = _bytes[_at + 1];
    var start = _at + 2;
    if (length >= 0x80) {
      final count = length & 0x7f;
      if (count == 0 || count > 4) throw const FormatException('unexpected DER length');
      length = 0;
      for (var i = 0; i < count; i++) {
        length = length << 8 | _bytes[start + i];
      }
      start += count;
    }
    final value = Uint8List.sublistView(_bytes, start, start + length);
    _at = start + length;
    return value;
  }

  _Der sequence() => _Der(_take(0x30));
  Uint8List octets() => _take(0x04);
  BigInt integer() => _unsigned(signedInteger());
  Uint8List signedInteger() => _take(0x02);

  Uint8List bitString() {
    final value = _take(0x03);
    if (value.isEmpty || value.first != 0) throw const FormatException('unexpected DER bit string');
    return Uint8List.sublistView(value, 1);
  }

  String oid() {
    final value = _take(0x06);
    final parts = [value.first ~/ 40, value.first % 40];
    var part = 0;
    for (final byte in value.skip(1)) {
      part = part << 7 | byte & 0x7f;
      if (byte & 0x80 == 0) {
        parts.add(part);
        part = 0;
      }
    }
    return parts.join('.');
  }

  String? contextOid(int number) => _bytes[_at] == 0xa0 + number ? _Der(_take(0xa0 + number)).oid() : null;
}

BigInt _unsigned(Uint8List bytes) => bytes.fold(BigInt.zero, (value, byte) => value << 8 | BigInt.from(byte));
