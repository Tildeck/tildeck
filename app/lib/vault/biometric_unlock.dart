import 'package:sodium/sodium_sumo.dart' show SecureKey;

import '../platform/biometric.dart';
import 'vault.dart';
import 'vault_crypto.dart';

/// Biometric unlock for a vault on this device (docs/security-model.md,
/// "Biometric unlock"): turning it on with the master password, unlocking
/// with it, and turning it off.
class BiometricUnlock {
  BiometricUnlock(this.vault, this.platform);

  final PersonalVault vault;

  /// Null where the system offers nothing.
  final BiometricPlatform? platform;

  Future<UnlockSupport> support() async => await platform?.supportForNewKey() ?? UnlockSupport.none;

  Future<bool> available() async => await support() != UnlockSupport.none;

  Future<bool> offered() async =>
      vault.biometricEnabled && (await platform?.canUseKey(screenLock: vault.biometricTakesScreenLock) ?? false);

  /// Turns it on: [password] must be the master password. False when it
  /// is not. Throws [BiometricException] when the system refuses.
  Future<bool> enable(String password, BiometricPromptText text) async {
    final p = platform;
    if (p == null) throw const BiometricException(BiometricFailure.unavailable);
    final keys = await vault.passwordKeys(password);
    if (keys == null) return false;
    keys.dispose();
    final vaultId = vault.vaultId;
    final crypto = vault.crypto;
    if (p.keepsKey) {
      final raw = crypto.newBiometricKey();
      try {
        final (:nonce, :ciphertext, :screenLock) = await p.protect(vaultId, raw, text);
        final bk = crypto.biometricKey(raw);
        try {
          await vault.enableBiometric(bk, protectedKey: Sealed(nonce, ciphertext), screenLock: screenLock);
        } finally {
          bk.dispose();
        }
      } finally {
        raw.fillRange(0, raw.length, 0);
      }
    } else {
      final signature = await p.enrollSigner(vaultId, VaultCrypto.biometricChallenge(vaultId));
      final bk = crypto.biometricKeyFromSignature(signature);
      try {
        await vault.enableBiometric(bk);
      } finally {
        bk.dispose();
      }
    }
    return true;
  }

  Future<bool> unlock(BiometricPromptText text) async {
    final p = platform;
    if (p == null || !vault.biometricEnabled) return false;
    final vaultId = vault.vaultId;
    final crypto = await VaultCrypto.load();
    SecureKey? bk;
    try {
      if (p.keepsKey) {
        final protectedKey = vault.biometricProtectedKey;
        if (protectedKey == null) {
          await vault.disableBiometric();
          return false;
        }
        final protected = (
          nonce: protectedKey.nonce,
          ciphertext: protectedKey.ciphertext,
          screenLock: vault.biometricTakesScreenLock,
        );
        bk = crypto.biometricKey(await p.release(vaultId, protected, text));
      } else {
        bk = crypto.biometricKeyFromSignature(await p.sign(vaultId, VaultCrypto.biometricChallenge(vaultId)));
      }
      if (!await vault.unlockWithBiometric(bk)) throw const BiometricException(BiometricFailure.failed);
      return true;
    } on BiometricException catch (e) {
      if (e.failure == BiometricFailure.invalidated) await vault.disableBiometric();
      if (e.failure == BiometricFailure.cancelled) return false;
      rethrow;
    } finally {
      bk?.dispose();
    }
  }

  /// Turns it off here: forgets `wrap_bio` and deletes the system's key.
  Future<void> disable() async {
    final vaultId = vault.vaultId;
    await vault.disableBiometric();
    try {
      await platform?.remove(vaultId);
    } on BiometricException {
      // Nothing left to delete, or the system refused: wrap_bio is gone
      // either way, and a leftover key opens nothing.
    }
  }
}
