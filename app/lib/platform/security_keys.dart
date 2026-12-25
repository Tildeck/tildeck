import 'dart:io';

import 'package:flutter/services.dart';

import '../one_at_a_time.dart';
import '../ssh/security_key_pair.dart';
import 'security_keys_windows.dart';

enum SecurityKeyFailure {
  cancelled,
  pinNeeded,
  pinWrong,
  pinLocked,
  pinBlocked,
  noPin,
  otherKey,
  algorithm,
  tooOld,
  notTouched,
  lost,
  unavailable,
  failed,
}

class SecurityKeyException implements Exception {
  const SecurityKeyException(this.failure, {this.triesLeft, this.detail});

  final SecurityKeyFailure failure;
  final int? triesLeft;
  final String? detail;

  @override
  String toString() => 'SecurityKeyException(${failure.name}${detail == null ? '' : ': $detail'})';
}

enum NfcState { none, off, on }

typedef SecurityKeyAnswer = ({Uint8List authenticatorData, Uint8List signature});

class SecurityKeyOperation<T> {
  SecurityKeyOperation(Future<T> answer, {required this._cancel}) {
    this.answer = answer.whenComplete(() => _ended = true);
  }

  late final Future<T> answer;
  final void Function() _cancel;
  var _ended = false;

  Future<void> stop() async {
    if (!_ended) _cancel();
    await answer.then((_) {}, onError: (_) {});
  }
}

abstract interface class SecurityKeys {
  bool get systemAsks;

  OneAtATime get prompts;

  Future<NfcState> nfc();

  SecurityKeyOperation<Uint8List> create({required SecurityKeyKind kind, required bool needsPin, Uint8List? pin});

  SecurityKeyOperation<SecurityKeyAnswer> sign(SecurityKeyPair key, Uint8List data, {Uint8List? pin});

  static SecurityKeys? get device => Platform.isAndroid
      ? ChannelSecurityKeys()
      : Platform.isWindows
      ? WindowsSecurityKeys()
      : null;
}

class ChannelSecurityKeys implements SecurityKeys {
  static const _channel = MethodChannel('tildeck/security_key');
  static var _operations = 0;

  @override
  bool get systemAsks => false;

  @override
  final prompts = OneAtATime();

  @override
  Future<NfcState> nfc() async {
    try {
      return NfcState.values.asNameMap()[await _channel.invokeMethod<String>('nfc')] ?? NfcState.none;
    } on PlatformException {
      return NfcState.none;
    } on MissingPluginException {
      return NfcState.none;
    }
  }

  @override
  SecurityKeyOperation<Uint8List> create({required SecurityKeyKind kind, required bool needsPin, Uint8List? pin}) =>
      _operation(
        'create',
        {'ed25519': kind == SecurityKeyKind.ed25519, 'needsPin': needsPin},
        pin,
        (answer) => answer['authenticatorData']! as Uint8List,
      );

  @override
  SecurityKeyOperation<SecurityKeyAnswer> sign(SecurityKeyPair key, Uint8List data, {Uint8List? pin}) => _operation(
    'sign',
    {
      'application': key.application,
      'keyHandle': key.keyHandle,
      'data': data,
      'needsTouch': key.needsTouch,
      'needsPin': key.needsPin,
    },
    pin,
    (answer) {
      return (
        authenticatorData: answer['authenticatorData']! as Uint8List,
        signature: answer['signature']! as Uint8List,
      );
    },
  );

  SecurityKeyOperation<T> _operation<T>(
    String method,
    Map<String, Object> request,
    Uint8List? pin,
    T Function(Map<Object?, Object?> answer) read,
  ) {
    final id = ++_operations;
    return SecurityKeyOperation(
      _call(method, {'operation': id, ...request, 'pin': ?pin}).then(read),
      cancel: () => _channel.invokeMethod<void>('cancel', {'operation': id}).ignore(),
    );
  }

  static Future<Map<Object?, Object?>> _call(String method, Map<String, Object> arguments) async {
    try {
      return (await _channel.invokeMapMethod<Object?, Object?>(method, arguments))!;
    } on PlatformException catch (e) {
      throw SecurityKeyException(
        SecurityKeyFailure.values.asNameMap()[e.code] ?? SecurityKeyFailure.failed,
        triesLeft: e.details as int?,
        detail: e.message,
      );
    } on MissingPluginException {
      throw const SecurityKeyException(SecurityKeyFailure.unavailable);
    }
  }
}
