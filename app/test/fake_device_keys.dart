import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' as pc;
import 'package:tildeck/platform/biometric.dart';
import 'package:tildeck/platform/device_key_chips.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/private_keys.dart';

import 'test_secrets.dart';

Uint8List der(int tag, List<int> content) {
  final length = content.length;
  final size = [for (var left = length; left > 0; left >>= 8) left & 0xff].reversed.toList();
  return Uint8List.fromList([
    tag,
    if (length < 0x80) length else ...[0x80 | size.length, ...size],
    ...content,
  ]);
}

Uint8List derSequence(List<List<int>> parts) => der(0x30, [for (final part in parts) ...part]);

Uint8List derInteger(BigInt value) {
  final hex = value.toRadixString(16);
  final even = hex.length.isOdd ? '0$hex' : hex;
  final bytes = [for (var i = 0; i < even.length; i += 2) int.parse(even.substring(i, i + 2), radix: 16)];
  return der(0x02, [if (bytes.first >= 0x80) 0, ...bytes]);
}

abstract class PlatformKey {
  Uint8List get subjectPublicKeyInfo;
  Uint8List sign(Uint8List data);
}

class EcPlatformKey implements PlatformKey {
  EcPlatformKey() : _d = BigInt.parse(testBytes(31).map((b) => b.toRadixString(16).padLeft(2, '0')).join(), radix: 16);

  final BigInt _d;
  final _curve = pc.ECCurve_secp256r1();

  Uint8List get point => (_curve.G * _d)!.getEncoded(false);
  pc.ECPublicKey get publicKey => pc.ECPublicKey(_curve.G * _d, _curve);

  @override
  Uint8List get subjectPublicKeyInfo => derSequence([
    derSequence([
      der(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01]),
      der(0x06, [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07]),
    ]),
    der(0x03, [0, ...point]),
  ]);

  @override
  Uint8List sign(Uint8List data) {
    final signer = pc.ECDSASigner(pc.SHA256Digest(), pc.HMac(pc.SHA256Digest(), 64))
      ..init(true, pc.PrivateKeyParameter<pc.ECPrivateKey>(pc.ECPrivateKey(_d, _curve)));
    final signature = signer.generateSignature(data) as pc.ECSignature;
    return derSequence([derInteger(signature.r), derInteger(signature.s)]);
  }
}

class RsaPlatformKey implements PlatformKey {
  RsaPlatformKey._(this.pair);

  static Future<RsaPlatformKey> create() async => RsaPlatformKey._(await Isolate.run(_newPair));

  static pc.RSAPrivateKey _newPair() {
    final random = Random.secure();
    final fortuna = pc.FortunaRandom()
      ..seed(pc.KeyParameter(Uint8List.fromList(List.generate(32, (_) => random.nextInt(256)))));
    final generator = pc.RSAKeyGenerator()
      ..init(pc.ParametersWithRandom(pc.RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64), fortuna));
    return generator.generateKeyPair().privateKey;
  }

  final pc.RSAPrivateKey pair;

  @override
  Uint8List get subjectPublicKeyInfo => derSequence([
    derSequence([
      der(0x06, [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]),
      der(0x05, []),
    ]),
    der(0x03, [
      0,
      ...derSequence([derInteger(pair.modulus!), derInteger(pair.publicExponent!)]),
    ]),
  ]);

  @override
  Uint8List sign(Uint8List data) => (pc.RSASigner(
    pc.SHA256Digest(),
    '0609608648016503040201',
  )..init(true, pc.PrivateKeyParameter<pc.RSAPrivateKey>(pair))).generateSignature(data).bytes;
}

class FakeChips implements DeviceKeyChips {
  FakeChips({this.newKey = _ecKey});

  static Future<PlatformKey> _ecKey() async => EcPlatformKey();

  final Future<PlatformKey> Function() newKey;
  final keys = <String, PlatformKey>{};
  final invalidated = <String>{};
  final prompts = <BiometricPromptText>[];
  bool enrolled = true;
  bool answers = true;
  BiometricFailure? next;
  Completer<void>? waitingForFinger;
  void Function()? whileCreating;

  @override
  Future<bool> supported() async => enrolled;

  @override
  Future<Uint8List> create(String id) async {
    _failIfTold();
    final key = keys[id] = await newKey();
    whileCreating?.call();
    return key.subjectPublicKeyInfo.asUnmodifiableView();
  }

  @override
  Future<ChipKeyState> stateOf(String id) async => !answers
      ? ChipKeyState.unavailable
      : invalidated.contains(id)
      ? ChipKeyState.invalidated
      : keys.containsKey(id)
      ? ChipKeyState.here
      : ChipKeyState.missing;

  @override
  Future<Uint8List> sign(String id, Uint8List data, BiometricPromptText text) async {
    final key = keys[id];
    if (key == null || invalidated.contains(id)) throw const BiometricException(BiometricFailure.invalidated);
    prompts.add(text);
    _failIfTold();
    await waitingForFinger?.future;
    return key.sign(data).asUnmodifiableView();
  }

  void _failIfTold() {
    final failure = next;
    next = null;
    if (failure != null) throw BiometricException(failure);
  }

  @override
  Future<void> cancelPrompt() async {
    final waiting = waitingForFinger;
    if (waiting == null || waiting.isCompleted) return;
    waiting.completeError(const BiometricException(BiometricFailure.interrupted));
  }

  @override
  Future<void> remove(String id) async {
    if (!answers) throw const BiometricException(BiometricFailure.failed);
    keys.remove(id);
    invalidated.remove(id);
  }
}

Uint8List blobOf(PlatformKey key) => sshKeyBlob(key.subjectPublicKeyInfo);

String publicKeyOf(PlatformKey key) => KeyInfo.ofBlob(blobOf(key), '').publicKey;
