import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:pinenacl/ed25519.dart' as nacl;
import 'package:pointycastle/export.dart' as pc;
import 'package:tildeck/one_at_a_time.dart';
import 'package:tildeck/platform/security_keys.dart';
import 'package:tildeck/ssh/security_key_pair.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectProblem;
import 'package:tildeck/ssh/signer.dart';

import 'fake_device_keys.dart';
import 'test_secrets.dart';

class _Credential {
  _Credential(this.kind, this.application, {required this.needsPin});

  final SecurityKeyKind kind;
  final String application;
  final bool needsPin;
  late final _ed25519 = nacl.SigningKey.fromSeed(Uint8List.fromList(testBytes(32)));
  late final _ecdsa = EcPlatformKey();

  List<int> get coseKey {
    if (kind == SecurityKeyKind.ed25519) {
      return [0xa4, 0x01, 0x01, 0x03, 0x27, 0x20, 0x06, 0x21, 0x58, 0x20, ..._ed25519.verifyKey.asTypedList];
    }
    final point = _ecdsa.point;
    return [
      ...[0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20],
      ...point.sublist(1, 33),
      ...[0x22, 0x58, 0x20],
      ...point.sublist(33),
    ];
  }

  Uint8List sign(Uint8List data) => kind == SecurityKeyKind.ed25519
      ? Uint8List.fromList(_ed25519.sign(data).signature.asTypedList)
      : _ecdsa.sign(data);
}

class FakeSecurityKeys implements SecurityKeys {
  FakeSecurityKeys({this.pin, this.systemAsks = false, this.nfcState = NfcState.none});

  String? pin;
  NfcState nfcState;
  bool alwaysAsksForPin = false;
  int triesLeft = 8;

  @override
  final bool systemAsks;

  @override
  final prompts = OneAtATime();

  final _credentials = <String, _Credential>{};
  final failures = <SecurityKeyException>[];
  final events = <String>[];
  Iterable<String> get requests => events.where((event) => event != 'cancelled');
  Completer<void>? waitingForTouch;
  int get cancelled => events.length - requests.length;
  int signatures = 0;

  static Uint8List _hash(List<int> data) => pc.SHA256Digest().process(Uint8List.fromList(data));

  @override
  Future<NfcState> nfc() async => nfcState;

  @override
  SecurityKeyOperation<Uint8List> create({required SecurityKeyKind kind, required bool needsPin, Uint8List? pin}) =>
      _operation('create', pin, needsPin: needsPin || this.pin != null, (flags) {
        final handle = testBytes(48);
        final credential = _credentials[base64.encode(handle)] = _Credential(kind, 'ssh:', needsPin: needsPin);
        const attestedCredential = 0x40;
        return Uint8List.fromList([
          ..._hash(utf8.encode('ssh:')),
          flags | attestedCredential,
          ...[0, 0, 0, 1],
          ...List.filled(16, 0),
          0,
          handle.length,
          ...handle,
          ...credential.coseKey,
        ]);
      });

  @override
  SecurityKeyOperation<SecurityKeyAnswer> sign(SecurityKeyPair key, Uint8List data, {Uint8List? pin}) {
    final credential = _credentials[base64.encode(key.keyHandle)];
    return _operation('sign', pin, needsPin: key.needsPin || alwaysAsksForPin, (flags) {
      if (credential == null || credential.application != key.application) {
        throw const SecurityKeyException(SecurityKeyFailure.otherKey);
      }
      final counter = ++signatures;
      final authenticatorData = Uint8List.fromList([
        ..._hash(utf8.encode(key.application)),
        key.needsTouch ? flags : flags & ~1,
        ...(ByteData(4)..setUint32(0, counter)).buffer.asUint8List(),
      ]);
      return (
        authenticatorData: authenticatorData,
        signature: credential.sign(Uint8List.fromList([...authenticatorData, ..._hash(data)])),
      );
    });
  }

  SecurityKeyOperation<T> _operation<T>(
    String name,
    Uint8List? given,
    T Function(int flags) answer, {
    required bool needsPin,
  }) {
    events.add(name);
    final stopped = Completer<Never>()..future.ignore();
    Future<T> run() async {
      await Future.any([waitingForTouch?.future ?? Future<void>.value(), stopped.future]);
      if (failures.isNotEmpty) throw failures.removeAt(0);
      if (needsPin && !systemAsks) {
        if (pin == null) throw const SecurityKeyException(SecurityKeyFailure.noPin);
        if (given == null) throw const SecurityKeyException(SecurityKeyFailure.pinNeeded);
        if (utf8.decode(given) != pin) {
          throw SecurityKeyException(SecurityKeyFailure.pinWrong, triesLeft: --triesLeft);
        }
      }
      return answer(0x01 | (needsPin ? 0x04 : 0));
    }

    return SecurityKeyOperation(
      run(),
      cancel: () {
        events.add('cancelled');
        if (!stopped.isCompleted) {
          stopped.completeError(const SecurityKeyException(SecurityKeyFailure.cancelled));
        }
      },
    );
  }

  Future<SecurityKeyPair> newKey(
    SecurityKeyKind kind, {
    bool needsPin = false,
    bool needsTouch = true,
    String comment = 'test',
  }) async {
    final touch = waitingForTouch;
    waitingForTouch = null;
    final creation = create(kind: kind, needsPin: needsPin, pin: _pinBytes);
    waitingForTouch = touch;
    final created = SecurityKeyPair.created(await creation.answer, needsPin: needsPin, comment: comment);
    events.clear();
    if (needsTouch) return created;
    return SecurityKeyPair(
      kind: created.kind,
      publicPart: created.publicPart,
      application: created.application,
      flags: created.flags & ~1,
      keyHandle: created.keyHandle,
      reserved: created.reserved,
      comment: created.comment,
    );
  }

  Uint8List? get _pinBytes => pin == null ? null : Uint8List.fromList(utf8.encode(pin!));

  Future<Uint8List> use(SecurityKeyPair key, SignRequest request) async {
    try {
      final answer = await sign(key, request.data, pin: _pinBytes).answer;
      return key.signature(authenticatorData: answer.authenticatorData, signature: answer.signature);
    } on SecurityKeyException {
      throw const SignerException(ConnectProblem.keyNotConfirmed);
    }
  }
}
