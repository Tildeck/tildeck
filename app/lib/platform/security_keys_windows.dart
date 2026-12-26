import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../one_at_a_time.dart';
import '../ssh/security_key_pair.dart';
import 'security_keys.dart';

class WindowsSecurityKeys implements SecurityKeys {
  static const _askCancelAgain = Duration(milliseconds: 300);

  @override
  bool get systemAsks => true;

  @override
  final prompts = OneAtATime();

  @override
  Future<NfcState> nfc() async => NfcState.none;

  @override
  SecurityKeyOperation<Uint8List> create({required SecurityKeyKind kind, required bool needsPin, Uint8List? pin}) =>
      _operation((window, cancellationId) => WebAuthn().create(window, cancellationId, kind, needsPin: needsPin));

  @override
  SecurityKeyOperation<SecurityKeyAnswer> sign(SecurityKeyPair key, Uint8List data, {Uint8List? pin}) {
    final (application, handle, needsPin) = (key.application, key.keyHandle, key.needsPin);
    return _operation(
      (window, cancellationId) =>
          WebAuthn().sign(window, cancellationId, application, handle, data, needsPin: needsPin),
    );
  }

  static SecurityKeyOperation<T> _operation<T>(T Function(int window, Uint8List cancellationId) work) {
    final WebAuthn api;
    final int window;
    final Uint8List cancellationId;
    try {
      api = WebAuthn();
      window = _tildeckWindow();
      cancellationId = api.newCancellationId();
    } on SecurityKeyException catch (e) {
      return SecurityKeyOperation(Future.error(e), cancel: () {});
    } on ArgumentError {
      return SecurityKeyOperation(
        Future.error(const SecurityKeyException(SecurityKeyFailure.unavailable)),
        cancel: () {},
      );
    }
    Timer? cancelling;
    final answer = _inIsolate(work, window, cancellationId).whenComplete(() => cancelling?.cancel());
    return SecurityKeyOperation(
      answer,
      cancel: () {
        api.cancel(cancellationId);
        cancelling ??= Timer.periodic(_askCancelAgain, (_) => api.cancel(cancellationId));
      },
    );
  }

  static Future<T> _inIsolate<T>(T Function(int, Uint8List) work, int window, Uint8List cancellationId) =>
      Isolate.run(() => work(window, cancellationId));

  static int _tildeckWindow() => using((arena) {
    final find = DynamicLibrary.open('user32.dll')
        .lookupFunction<IntPtr Function(Pointer<Utf16>, Pointer<Utf16>), int Function(Pointer<Utf16>, Pointer<Utf16>)>(
          'FindWindowW',
        );
    return find('TILDECK_WINDOW'.toNativeUtf16(allocator: arena), nullptr);
  });
}

final class Guid extends Struct {
  @Array(16)
  external Array<Uint8> bytes;
}

final class RpEntity extends Struct {
  @Uint32()
  external int version;
  external Pointer<Utf16> id;
  external Pointer<Utf16> name;
  external Pointer<Utf16> icon;
}

final class UserEntity extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int idLength;
  external Pointer<Uint8> id;
  external Pointer<Utf16> name;
  external Pointer<Utf16> icon;
  external Pointer<Utf16> displayName;
}

final class ClientData extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int length;
  external Pointer<Uint8> data;
  external Pointer<Utf16> hashAlgorithm;
}

final class CoseParameter extends Struct {
  @Uint32()
  external int version;
  external Pointer<Utf16> credentialType;
  @Int32()
  external int algorithm;
}

final class CoseParameters extends Struct {
  @Uint32()
  external int count;
  external Pointer<CoseParameter> parameters;
}

final class Credential extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int idLength;
  external Pointer<Uint8> id;
  external Pointer<Utf16> credentialType;
}

final class Credentials extends Struct {
  @Uint32()
  external int count;
  external Pointer<Credential> credentials;
}

final class CredProtect extends Struct {
  @Uint32()
  external int protection;
  @Int32()
  external int required;
}

final class Extension extends Struct {
  external Pointer<Utf16> identifier;
  @Uint32()
  external int length;
  external Pointer<Void> value;
}

final class Extensions extends Struct {
  @Uint32()
  external int count;
  external Pointer<Extension> extensions;
}

final class MakeCredentialOptions extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int timeoutMilliseconds;
  external Credentials excluded;
  external Extensions extensions;
  @Uint32()
  external int attachment;
  @Int32()
  external int requireResidentKey;
  @Uint32()
  external int userVerification;
  @Uint32()
  external int attestation;
  @Uint32()
  external int flags;
  external Pointer<Guid> cancellationId;
}

final class GetAssertionOptions extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int timeoutMilliseconds;
  external Credentials allowed;
  external Extensions extensions;
  @Uint32()
  external int attachment;
  @Uint32()
  external int userVerification;
  @Uint32()
  external int flags;
  external Pointer<Utf16> u2fAppId;
  external Pointer<Int32> usedU2fAppId;
  external Pointer<Guid> cancellationId;
}

final class CredentialAttestation extends Struct {
  @Uint32()
  external int version;
  external Pointer<Utf16> format;
  @Uint32()
  external int authenticatorDataLength;
  external Pointer<Uint8> authenticatorData;
}

final class Assertion extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int authenticatorDataLength;
  external Pointer<Uint8> authenticatorData;
  @Uint32()
  external int signatureLength;
  external Pointer<Uint8> signature;
}

typedef _MakeCredential<R, W> =
    R Function(
      W,
      Pointer<RpEntity>,
      Pointer<UserEntity>,
      Pointer<CoseParameters>,
      Pointer<ClientData>,
      Pointer<MakeCredentialOptions>,
      Pointer<Pointer<CredentialAttestation>>,
    );
typedef _GetAssertion<R, W> =
    R Function(W, Pointer<Utf16>, Pointer<ClientData>, Pointer<GetAssertionOptions>, Pointer<Pointer<Assertion>>);

class WebAuthn {
  WebAuthn() : _dll = DynamicLibrary.open('webauthn.dll');

  final DynamicLibrary _dll;

  late final _makeCredential = _dll.lookupFunction<_MakeCredential<Int32, IntPtr>, _MakeCredential<int, int>>(
    'WebAuthNAuthenticatorMakeCredential',
  );
  late final _getAssertion = _dll.lookupFunction<_GetAssertion<Int32, IntPtr>, _GetAssertion<int, int>>(
    'WebAuthNAuthenticatorGetAssertion',
  );
  late final _freeAttestation = _dll
      .lookupFunction<Void Function(Pointer<CredentialAttestation>), void Function(Pointer<CredentialAttestation>)>(
        'WebAuthNFreeCredentialAttestation',
      );
  late final _freeAssertion = _dll.lookupFunction<Void Function(Pointer<Assertion>), void Function(Pointer<Assertion>)>(
    'WebAuthNFreeAssertion',
  );
  late final _getCancellationId = _dll.lookupFunction<Int32 Function(Pointer<Guid>), int Function(Pointer<Guid>)>(
    'WebAuthNGetCancellationId',
  );
  late final _cancel = _dll.lookupFunction<Int32 Function(Pointer<Guid>), int Function(Pointer<Guid>)>(
    'WebAuthNCancelCurrentOperation',
  );

  static const _version1 = 1, _makeCredentialOptionsVersion = 2, _getAssertionOptionsVersion = 3;
  static const _timeoutMilliseconds = 60000;
  static const _anyAttachment = 0, _crossPlatform = 2;
  static const _verificationRequired = 1, _verificationDiscouraged = 3;
  static const _noAttestation = 1;
  static const _es256 = -7, _edDsa = -8;
  static const _verificationAlwaysProtection = 3;

  @visibleForTesting
  void lookUpEverything() => [
    _makeCredential,
    _getAssertion,
    _freeAttestation,
    _freeAssertion,
    _getCancellationId,
    _cancel,
  ];

  Uint8List newCancellationId() => using((arena) {
    final id = arena<Guid>();
    _check(_getCancellationId(id));
    return Uint8List.fromList(id.cast<Uint8>().asTypedList(sizeOf<Guid>()));
  });

  void cancel(Uint8List cancellationId) => using((arena) => _cancel(_guid(arena, cancellationId)));

  Uint8List create(int window, Uint8List cancellationId, SecurityKeyKind kind, {required bool needsPin}) =>
      using((arena) {
        final random = Random.secure();
        Uint8List fresh() => Uint8List.fromList([for (var i = 0; i < 32; i++) random.nextInt(256)]);
        final name = _text(arena, 'Tildeck');
        final rp = arena<RpEntity>();
        rp.ref
          ..version = _version1
          ..id = _text(arena, SecurityKeyPair.sshApplication)
          ..name = name;
        final user = arena<UserEntity>();
        user.ref
          ..version = _version1
          ..idLength = 32
          ..id = _bytes(arena, fresh())
          ..name = name
          ..displayName = name;
        final parameter = arena<CoseParameter>();
        parameter.ref
          ..version = _version1
          ..credentialType = _text(arena, 'public-key')
          ..algorithm = kind == SecurityKeyKind.ed25519 ? _edDsa : _es256;
        final parameters = arena<CoseParameters>();
        parameters.ref
          ..count = 1
          ..parameters = parameter;
        final options = arena<MakeCredentialOptions>();
        options.ref
          ..version = _makeCredentialOptionsVersion
          ..timeoutMilliseconds = _timeoutMilliseconds
          ..attachment = _crossPlatform
          ..userVerification = needsPin ? _verificationRequired : _verificationDiscouraged
          ..attestation = _noAttestation
          ..cancellationId = _guid(arena, cancellationId);
        if (needsPin) {
          final protection = arena<CredProtect>();
          protection.ref
            ..protection = _verificationAlwaysProtection
            ..required = 1;
          final extension = arena<Extension>();
          extension.ref
            ..identifier = _text(arena, 'credProtect')
            ..length = sizeOf<CredProtect>()
            ..value = protection.cast();
          options.ref.extensions
            ..count = 1
            ..extensions = extension;
        }
        final made = arena<Pointer<CredentialAttestation>>();
        _check(_makeCredential(window, rp, user, parameters, _clientData(arena, fresh()), options, made));
        try {
          final attestation = made.value.ref;
          return _copy(attestation.authenticatorData, attestation.authenticatorDataLength);
        } finally {
          _freeAttestation(made.value);
        }
      });

  SecurityKeyAnswer sign(
    int window,
    Uint8List cancellationId,
    String application,
    Uint8List keyHandle,
    Uint8List data, {
    required bool needsPin,
  }) => using((arena) {
    final credential = arena<Credential>();
    credential.ref
      ..version = _version1
      ..idLength = keyHandle.length
      ..id = _bytes(arena, keyHandle)
      ..credentialType = _text(arena, 'public-key');
    final options = arena<GetAssertionOptions>();
    options.ref
      ..version = _getAssertionOptionsVersion
      ..timeoutMilliseconds = _timeoutMilliseconds
      ..attachment = _anyAttachment
      ..userVerification = needsPin ? _verificationRequired : _verificationDiscouraged
      ..cancellationId = _guid(arena, cancellationId);
    options.ref.allowed
      ..count = 1
      ..credentials = credential;
    final got = arena<Pointer<Assertion>>();
    _check(_getAssertion(window, _text(arena, application), _clientData(arena, data), options, got));
    try {
      final assertion = got.value.ref;
      return (
        authenticatorData: _copy(assertion.authenticatorData, assertion.authenticatorDataLength),
        signature: _copy(assertion.signature, assertion.signatureLength),
      );
    } finally {
      _freeAssertion(got.value);
    }
  });

  static Pointer<ClientData> _clientData(Arena arena, Uint8List data) {
    final client = arena<ClientData>();
    client.ref
      ..version = _version1
      ..length = data.length
      ..data = _bytes(arena, data)
      ..hashAlgorithm = _text(arena, 'SHA-256');
    return client;
  }

  static Pointer<Utf16> _text(Arena arena, String text) => text.toNativeUtf16(allocator: arena);

  static Pointer<Uint8> _bytes(Arena arena, Uint8List bytes) =>
      arena<Uint8>(bytes.length)..asTypedList(bytes.length).setAll(0, bytes);

  static Pointer<Guid> _guid(Arena arena, Uint8List bytes) => _bytes(arena, bytes).cast();

  static Uint8List _copy(Pointer<Uint8> bytes, int length) => Uint8List.fromList(bytes.asTypedList(length));

  static void _check(int result) {
    if (result < 0) throw windowsSecurityKeyProblem(result);
  }
}

@visibleForTesting
SecurityKeyException windowsSecurityKeyProblem(int result) {
  final code = result.toUnsigned(32);
  return switch (code) {
    0x80090036 || 0x800704c7 || 0x800705b4 => const SecurityKeyException(SecurityKeyFailure.cancelled),
    0x80090011 || 0x80090035 => const SecurityKeyException(SecurityKeyFailure.otherKey),
    0x80090029 || 0x80070032 || 0x80090027 => const SecurityKeyException(SecurityKeyFailure.algorithm),
    _ => SecurityKeyException(SecurityKeyFailure.failed, detail: '0x${code.toRadixString(16)}'),
  };
}
