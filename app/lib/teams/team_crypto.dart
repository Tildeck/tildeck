import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

import '../vault/vault_crypto.dart' show Sealed;

typedef SharedVaultPlace = ({String team, String vault, int generation});

typedef SharedRecordHead = ({String id, int version, bool deleted, String author});

typedef PublicMemberKeys = ({String signing, String receiving});

class MemberKeys {
  MemberKeys(KeyPair signing, KeyPair receiving)
    : public = (signing: base64.encode(signing.publicKey), receiving: base64.encode(receiving.publicKey)),
      _held = (signing: signing.secretKey, receiving: receiving.secretKey);

  final PublicMemberKeys public;
  ({SecureKey signing, SecureKey receiving})? _held;

  ({SecureKey signing, SecureKey receiving}) get _secret => _held ?? (throw StateError('the vault is locked'));

  void dispose() {
    _held?.signing.dispose();
    _held?.receiving.dispose();
    _held = null;
  }
}

class TeamCrypto {
  const TeamCrypto(this._sodium);

  final SodiumSumo _sodium;

  static const _memberKeysContext = 'tdteam01';
  static const _hashLength = 32;
  static const _securityNumberGroups = 8;
  static const _bytesInGroup = 5;

  MemberKeys memberKeys(SecureKey vaultKey) {
    final signingSeed = _seed(vaultKey, 1), receivingSeed = _seed(vaultKey, 2);
    try {
      return MemberKeys(_sodium.crypto.sign.seedKeyPair(signingSeed), _sodium.crypto.box.seedKeyPair(receivingSeed));
    } finally {
      signingSeed.dispose();
      receivingSeed.dispose();
    }
  }

  SecureKey _seed(SecureKey vaultKey, int id) => _sodium.crypto.kdf.deriveFromKey(
    masterKey: vaultKey,
    context: _memberKeysContext,
    subkeyId: BigInt.from(id),
    subkeyLen: 32,
  );

  String securityNumber(String accountId, PublicMemberKeys keys) {
    final hash = _sodium.crypto.genericHash(
      message: _text('tildeck:member-keys:v1|$accountId|${keys.signing}|${keys.receiving}'),
      outLen: _securityNumberGroups * _bytesInGroup,
    );
    return [
      for (var start = 0; start < hash.length; start += _bytesInGroup)
        '${_bigEndian(hash.sublist(start, start + _bytesInGroup)) % 100000}'.padLeft(5, '0'),
    ].join(' ');
  }

  static int _bigEndian(Uint8List bytes) => bytes.fold(0, (number, byte) => number * 256 + byte);

  String randomText() => base64.encode(_sodium.randombytes.buf(_hashLength));

  String eventHash(Uint8List event) => base64.encode(_sodium.crypto.genericHash(message: event, outLen: _hashLength));

  Uint8List signEvent(MemberKeys keys, Uint8List event) =>
      _sodium.crypto.sign.detached(message: _signedEvent(event), secretKey: keys._secret.signing);

  bool eventSignatureHolds(PublicMemberKeys keys, Uint8List event, Uint8List signature) =>
      signature.length == _sodium.crypto.sign.bytes &&
      _sodium.crypto.sign.verifyDetached(
        message: _signedEvent(event),
        signature: signature,
        publicKey: base64.decode(keys.signing),
      );

  SecureKey newSharedKey() => _sodium.crypto.aeadXChaCha20Poly1305IETF.keygen();

  String sharedKeyCheck(SecureKey sharedKey, {required String team, required String vault}) => base64.encode(
    _sodium.crypto.genericHash(
      message: _text('tildeck:shared-vault-key:v1|$team|$vault'),
      outLen: _hashLength,
      key: sharedKey,
    ),
  );

  Uint8List sealSharedKey(SecureKey sharedKey, PublicMemberKeys receiver) => sharedKey.runUnlockedSync((bytes) {
    final copy = Uint8List.fromList(bytes);
    try {
      return _sodium.crypto.box.seal(message: copy, publicKey: base64.decode(receiver.receiving));
    } finally {
      copy.fillRange(0, copy.length, 0);
    }
  });

  SecureKey? openSharedKey(
    MemberKeys keys,
    Uint8List sealed, {
    required String check,
    required String team,
    required String vault,
  }) {
    final Uint8List bytes;
    try {
      bytes = _sodium.crypto.box.sealOpen(
        cipherText: sealed,
        publicKey: base64.decode(keys.public.receiving),
        secretKey: keys._secret.receiving,
      );
    } on SodiumException {
      return null;
    }
    try {
      if (bytes.length != _sodium.crypto.aeadXChaCha20Poly1305IETF.keyBytes) return null;
      final sharedKey = SecureKey.fromList(_sodium, bytes);
      if (sharedKeyCheck(sharedKey, team: team, vault: vault) == check) return sharedKey;
      sharedKey.dispose();
      return null;
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Uint8List signRecord(MemberKeys keys, SharedVaultPlace place, SharedRecordHead head, Sealed content) =>
      _sodium.crypto.sign.detached(message: _signedRecord(place, head, content), secretKey: keys._secret.signing);

  bool recordSignatureHolds(
    PublicMemberKeys keys,
    SharedVaultPlace place,
    SharedRecordHead head,
    Sealed content,
    Uint8List signature,
  ) =>
      signature.length == _sodium.crypto.sign.bytes &&
      _sodium.crypto.sign.verifyDetached(
        message: _signedRecord(place, head, content),
        signature: signature,
        publicKey: base64.decode(keys.signing),
      );

  Uint8List _signedRecord(SharedVaultPlace place, SharedRecordHead head, Sealed content) => _text(
    [
      'tildeck:shared-record-signature:v1',
      place.team,
      place.vault,
      place.generation,
      head.id,
      head.version,
      head.deleted ? 1 : 0,
      head.author,
      base64.encode(content.nonce),
      base64.encode(_sodium.crypto.genericHash(message: content.ciphertext, outLen: _hashLength)),
    ].join('|'),
  );

  static Uint8List _signedEvent(Uint8List event) => Uint8List.fromList([..._text('tildeck:team-event:v1|'), ...event]);

  static Uint8List _text(String text) => Uint8List.fromList(utf8.encode(text));
}
