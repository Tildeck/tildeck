import 'dart:io';

import 'package:flutter/services.dart';

import '../one_at_a_time.dart';

/// Why the system did not give the key.
enum BiometricFailure {
  /// The user cancelled, or chose the master password instead.
  cancelled,

  /// The system closed the prompt, not the user: the app left the screen,
  /// or the prompt was opened while it was not in front. Ask again later.
  interrupted,

  /// The key is gone: a new fingerprint was enrolled (Android), or the
  /// Windows Hello key was deleted. Biometric unlock must be turned on again.
  invalidated,

  /// Biometrics are not set up on this device, or not available now.
  unavailable,
  unprotected,
  failed,
}

class BiometricException implements Exception {
  const BiometricException(this.failure, [this.message]);

  final BiometricFailure failure;
  final String? message;

  @override
  String toString() => 'BiometricException(${failure.name}${message == null ? '' : ': $message'})';
}

enum UnlockSupport { none, biometric, screenLock }

/// The words of the Android prompt; Windows Hello shows its own.
class BiometricPromptText {
  const BiometricPromptText({required this.title, required this.subtitle, required this.cancel});

  final String title;
  final String subtitle;
  final String cancel;

  Map<String, String> toMap() => {'title': title, 'subtitle': subtitle, 'cancel': cancel};
}

typedef ProtectedKey = ({Uint8List nonce, Uint8List ciphertext, bool screenLock});

/// What the operating system does for biometric unlock
/// (docs/security-model.md, "Biometric unlock").
abstract class BiometricPlatform {
  /// Android keeps `BK` itself, encrypted by a Keystore key; Windows derives
  /// it from a Windows Hello signature.
  bool get keepsKey;

  Future<UnlockSupport> supportForNewKey();

  Future<bool> canUseKey({required bool screenLock});

  Future<ProtectedKey> protect(String vaultId, Uint8List key, BiometricPromptText text);

  Future<Uint8List> release(String vaultId, ProtectedKey protected, BiometricPromptText text);

  /// Windows: creates the vault's Hello key and signs [challenge] with it.
  Future<Uint8List> enrollSigner(String vaultId, Uint8List challenge);

  /// Windows: signs [challenge] with the vault's Hello key.
  Future<Uint8List> sign(String vaultId, Uint8List challenge);

  /// Deletes the vault's Keystore or Hello key.
  Future<void> remove(String vaultId);

  /// The platform's own, or null where there is none.
  static BiometricPlatform? get device =>
      Platform.isAndroid || Platform.isWindows ? const ChannelBiometricPlatform() : null;
}

final biometricPrompts = OneAtATime();

const _channel = MethodChannel('tildeck/biometric');

Future<T> callBiometrics<T>(String method, [Map<String, Object?>? args]) async {
  try {
    final result = await _channel.invokeMethod<T>(method, args);
    if (result == null && null is! T) throw const BiometricException(BiometricFailure.failed, 'no result');
    return result as T;
  } on PlatformException catch (e) {
    final failure = switch (e.code) {
      'cancelled' => BiometricFailure.cancelled,
      'interrupted' => BiometricFailure.interrupted,
      'invalidated' || 'not_found' => BiometricFailure.invalidated,
      'unavailable' => BiometricFailure.unavailable,
      'unprotected' => BiometricFailure.unprotected,
      _ => BiometricFailure.failed,
    };
    throw BiometricException(failure, e.message);
  } on MissingPluginException {
    throw const BiometricException(BiometricFailure.unavailable);
  }
}

/// The native side: MainActivity.kt on Android, the runner on Windows.
class ChannelBiometricPlatform implements BiometricPlatform {
  const ChannelBiometricPlatform();

  @override
  bool get keepsKey => Platform.isAndroid;

  @override
  Future<UnlockSupport> supportForNewKey() => _support();

  @override
  Future<bool> canUseKey({required bool screenLock}) async =>
      await _support({'screenLock': screenLock}) != UnlockSupport.none;

  Future<UnlockSupport> _support([Map<String, Object?>? key]) async {
    try {
      return switch (await callBiometrics<String>('support', key)) {
        'available' => UnlockSupport.biometric,
        'screen_lock' => UnlockSupport.screenLock,
        _ => UnlockSupport.none,
      };
    } on BiometricException {
      return UnlockSupport.none;
    }
  }

  @override
  Future<ProtectedKey> protect(String vaultId, Uint8List key, BiometricPromptText text) async {
    final result = await biometricPrompts.run(
      () => callBiometrics<Map<Object?, Object?>>('enroll', {'vaultId': vaultId, 'key': key, ...text.toMap()}),
    );
    return (
      nonce: result['nonce']! as Uint8List,
      ciphertext: result['ciphertext']! as Uint8List,
      screenLock: result['screenLock'] == true,
    );
  }

  @override
  Future<Uint8List> release(String vaultId, ProtectedKey protected, BiometricPromptText text) => biometricPrompts.run(
    () => callBiometrics<Uint8List>('obtain', {
      'vaultId': vaultId,
      'nonce': protected.nonce,
      'ciphertext': protected.ciphertext,
      'screenLock': protected.screenLock,
      ...text.toMap(),
    }),
  );

  @override
  Future<Uint8List> enrollSigner(String vaultId, Uint8List challenge) =>
      biometricPrompts.run(() => callBiometrics<Uint8List>('enroll', {'vaultId': vaultId, 'challenge': challenge}));

  @override
  Future<Uint8List> sign(String vaultId, Uint8List challenge) =>
      biometricPrompts.run(() => callBiometrics<Uint8List>('obtain', {'vaultId': vaultId, 'challenge': challenge}));

  @override
  Future<void> remove(String vaultId) => callBiometrics<void>('remove', {'vaultId': vaultId});
}
