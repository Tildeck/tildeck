import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/ssh_message.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/utils/bcrypt.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'private_keys.dart';

enum SecurityKeyKind {
  ed25519('sk-ssh-ed25519@openssh.com'),
  ecdsa('sk-ecdsa-sha2-nistp256@openssh.com');

  const SecurityKeyKind(this.type);
  final String type;

  static SecurityKeyKind? ofType(String type) => values.where((kind) => kind.type == type).firstOrNull;

  static SecurityKeyKind? ofPublicKey(Uint8List blob) => ofType(SSHHostKey.getType(blob));
}

class SecurityKeyPair with OpenSSHKeyPair {
  const SecurityKeyPair({
    required this.kind,
    required this.publicPart,
    required this.application,
    required this.flags,
    required this.keyHandle,
    required this.reserved,
    required this.comment,
  });

  static const sshApplication = 'ssh:';
  static const _touch = 0x01, _verify = 0x04;

  final SecurityKeyKind kind;
  final Uint8List publicPart;
  final String application;
  final int flags;
  final Uint8List keyHandle;
  final Uint8List reserved;

  @override
  final String comment;

  @override
  String get name => kind.type;

  @override
  String get type => kind.type;

  bool get needsTouch => flags & _touch != 0;
  bool get needsPin => flags & _verify != 0;

  factory SecurityKeyPair.read(OpenSSHKeyPairs file, String? passphrase) {
    final reader = SSHMessageReader(file.isEncrypted ? _decrypted(file, passphrase!) : file.privateKeyBlob);
    if (reader.readUint32() != reader.readUint32()) throw SSHKeyDecryptError('Invalid passphrase');
    final kind = SecurityKeyKind.ofType(reader.readUtf8()) ?? (throw UnsupportedError('key type'));
    if (kind == SecurityKeyKind.ecdsa && reader.readUtf8() != 'nistp256') throw const FormatException('curve');
    final publicPart = reader.readString();
    final application = reader.readUtf8();
    if (!application.startsWith(sshApplication)) throw UnsupportedError('application');
    return SecurityKeyPair(
      kind: kind,
      publicPart: publicPart,
      application: application,
      flags: reader.readUint8(),
      keyHandle: reader.readString(),
      reserved: reader.readString(),
      comment: reader.readUtf8(allowMalformed: true),
    );
  }

  factory SecurityKeyPair.created(Uint8List authenticatorData, {required bool needsPin, required String comment}) {
    const beforeCredential = 32 + 1 + 4 + 16;
    final idLength = ByteData.sublistView(authenticatorData).getUint16(beforeCredential);
    const idStart = beforeCredential + 2;
    final keyStart = idStart + idLength;
    final (kind, publicPart) = _publicPart(Uint8List.sublistView(authenticatorData, keyStart));
    return SecurityKeyPair(
      kind: kind,
      publicPart: publicPart,
      application: sshApplication,
      flags: _touch | (needsPin ? _verify : 0),
      keyHandle: Uint8List.fromList(Uint8List.sublistView(authenticatorData, idStart, keyStart)),
      reserved: Uint8List(0),
      comment: comment,
    );
  }

  static const _coordinate = 32;
  static const _coseEd25519 = [0xa4, 0x01, 0x01, 0x03, 0x27, 0x20, 0x06, 0x21, 0x58, _coordinate];
  static const _coseP256 = [0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, _coordinate];
  static const _coseP256Y = [0x22, 0x58, _coordinate];

  static (SecurityKeyKind, Uint8List) _publicPart(Uint8List cose) {
    Uint8List after(int start, List<int> expected) {
      final end = start + expected.length;
      if (!listEquals(Uint8List.sublistView(cose, start, end), expected)) throw const FormatException('public key');
      return Uint8List.sublistView(cose, end, end + _coordinate);
    }

    if (cose.first == _coseEd25519.first) {
      return (SecurityKeyKind.ed25519, Uint8List.fromList(after(0, _coseEd25519)));
    }
    final x = after(0, _coseP256);
    final y = after(_coseP256.length + _coordinate, _coseP256Y);
    return (SecurityKeyKind.ecdsa, Uint8List.fromList([0x04, ...x, ...y]));
  }

  static Uint8List _decrypted(OpenSSHKeyPairs file, String passphrase) {
    final cipher = SSHCipherType.fromName(file.cipherName) ?? (throw UnsupportedError(file.cipherName));
    final options = file.kdfOptions as OpenSSHBcryptKdfOptions;
    final secret = Uint8List.fromList(utf8.encode(passphrase));
    final keyAndIv = Uint8List(cipher.keySize + cipher.ivSize);
    final derived = bcrypt_pbkdf(
      secret,
      secret.length,
      options.salt,
      options.salt.length,
      keyAndIv,
      keyAndIv.length,
      options.rounds,
    );
    if (derived != 0) throw const FormatException('bcrypt options');
    final decryptor = cipher.createCipher(
      Uint8List.sublistView(keyAndIv, 0, cipher.keySize),
      Uint8List.sublistView(keyAndIv, cipher.keySize),
      forEncryption: false,
    );
    final data = file.privateKeyBlob;
    if (data.length % decryptor.blockSize != 0) throw const FormatException('length');
    final plain = Uint8List(data.length);
    for (var at = 0; at < data.length; at += decryptor.blockSize) {
      decryptor.processBlock(data, at, plain, at);
    }
    return plain;
  }

  void _writePublicPart(SSHMessageWriter writer) {
    if (kind == SecurityKeyKind.ecdsa) writer.writeUtf8('nistp256');
    writer
      ..writeString(publicPart)
      ..writeUtf8(application);
  }

  @override
  SSHHostKey toPublicKey() {
    final writer = SSHMessageWriter()..writeUtf8(kind.type);
    _writePublicPart(writer);
    return SSHRawHostKey(writer.takeBytes());
  }

  @override
  void writeTo(SSHMessageWriter writer) {
    _writePublicPart(writer);
    writer
      ..writeUint8(flags)
      ..writeString(keyHandle)
      ..writeString(reserved)
      ..writeUtf8(comment);
  }

  Uint8List signature({required Uint8List authenticatorData, required Uint8List signature}) {
    const flagsAt = 32, counterAt = 33, end = 37;
    final numbers = kind == SecurityKeyKind.ecdsa ? sshEcdsaNumbers(signature) : signature;
    return Uint8List.fromList([
      ...sshString(ascii.encode(kind.type)),
      ...sshString(numbers),
      authenticatorData[flagsAt],
      ...Uint8List.sublistView(authenticatorData, counterAt, end),
    ]);
  }

  @override
  SSHSignature sign(Uint8List data) => throw UnsupportedError('the security key signs, not the app');
}
