import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;
import 'package:tildeck_api/api.dart' as api;

import '../vault/vault.dart';
import '../vault/vault_crypto.dart';
import '../vault/when_unlocked.dart';
import 'recovery_key.dart';
import 'sync_engine.dart';
import 'sync_server.dart';

/// The typed master password is not this vault's.
class WrongMasterPassword implements Exception {
  const WrongMasterPassword();
}

/// The account has two-factor sign-in on: the same request needs a code
/// from the authenticator app as well. The key itself was right.
class TotpRequired implements Exception {
  const TotpRequired();
}

class DeletionScheduled implements Exception {
  const DeletionScheduled(this.eraseAt);

  final DateTime eraseAt;
}

class PasswordChangedElsewhere implements Exception {
  const PasswordChangedElsewhere();
}

/// The account holds a different vault than the one on this device.
class DifferentVault implements Exception {
  const DifferentVault([this.choice]);

  final OtherVault? choice;
}

/// The typed recovery key is not a recovery key: a typo, caught by its
/// checksum before any request.
class InvalidRecoveryKey implements Exception {
  const InvalidRecoveryKey();
}

/// A new device signed in and waits for approval from another device or
/// by email. It holds the keys of the typed master password until the
/// approval is collected or the wait is abandoned.
class PendingDevice {
  PendingDevice._(this._service, this._server, this._address, this._email, this._deviceName, this._keys, this.pending);

  final AccountService _service;
  final SyncServer _server;
  final String _address;
  final String _email;
  final String _deviceName;
  PasswordKeys? _keys;
  final SigninPending pending;

  String get deviceName => _deviceName;

  /// True once approved and the vault is open on this device; false while
  /// the approval is still missing, or while this device's vault is locked
  /// (collecting consumes the approval, and the vault must be open to join
  /// it to the account). Throws [SyncFailure] for anything else (a revoked
  /// request, for one).
  Future<bool> collect() async {
    final keys = _keys;
    if (keys == null) throw StateError('abandoned');
    if (_service.vault.status == VaultStatus.locked) return false;
    final SignedIn signedIn;
    try {
      signedIn = await _server.claim(pending.deviceId, pending.claimToken);
    } on SyncFailure catch (e) {
      if (e.code == 'device_pending') return false;
      rethrow;
    }
    if (_keys == null) throw StateError('abandoned');
    await _service._open(signedIn, keys, _address, _email, pending.deviceId, _deviceName);
    abandon();
    return true;
  }

  /// Forgets the keys; a later sign-in starts a new request.
  void abandon() {
    _keys?.dispose();
    _keys = null;
  }
}

class OtherVault {
  OtherVault._(this.service, this.account, this._kdf, this._wrapPw, this._vaultId, this._vaultKey);

  final AccountService service;
  final SyncAccount account;
  final KdfParams _kdf;
  final Sealed _wrapPw;
  final String _vaultId;
  SecureKey? _vaultKey;
  bool _switching = false;
  bool _leftWhileSwitching = false;

  bool get switching => _switching;

  Future<({int added, int already})> bringEntries() => _switch(bringEntries: true);

  Future<void> replaceVault() => _switch(bringEntries: false);

  Future<({int added, int already})> _switch({required bool bringEntries}) async {
    final key = _vaultKey;
    if (key == null) throw StateError('abandoned');
    final everything = await service.engine.serverFor(account.server).pullAll(account.token);
    if (_vaultKey == null) throw StateError('abandoned');
    _vaultKey = null;
    _switching = true;
    try {
      return await service.vault.switchTo(
        vaultId: _vaultId,
        kdf: _kdf,
        wrapPw: _wrapPw,
        vaultKey: key,
        account: account,
        records: everything.records,
        cursor: everything.revision,
        bringEntries: bringEntries,
      );
    } catch (_) {
      _vaultKey = key;
      if (_leftWhileSwitching) await abandon();
      rethrow;
    } finally {
      _switching = false;
    }
  }

  Future<void> abandon() async {
    if (_switching) _leftWhileSwitching = true;
    final key = _vaultKey;
    if (key == null) return;
    _vaultKey = null;
    key.dispose();
    try {
      await service.engine.serverFor(account.server).revoke(account.token, account.deviceId);
    } on SyncFailure {
      return;
    }
  }
}

/// Registration and sign-in (docs/security-model.md, "Accounts and
/// devices"), connecting the vault on this device to a sync account.
class AccountService {
  AccountService({required this.vault, required this.engine});

  final PersonalVault vault;
  final SyncEngine engine;

  Future<VaultCrypto> _anyCrypto() async => vault.isUnlocked ? vault.crypto : await VaultCrypto.load();

  void _requireAccount(SyncAccount? before) {
    final unchanged = before == null ? vault.account == null : before.isSameSignIn(vault.account);
    if (!unchanged) throw StateError('another account since the request began');
  }

  Future<String> newRecoveryKey(String password) async {
    if (vault.status != VaultStatus.missing) (await _provenKeys(password)).dispose();
    final crypto = await _anyCrypto();
    final recoveryKey = crypto.newRecoveryKey();
    try {
      return RecoveryKeyCodec(crypto).encode(recoveryKey);
    } finally {
      recoveryKey.fillRange(0, recoveryKey.length, 0);
    }
  }

  Future<void> register({
    required String address,
    required String email,
    required String password,
    required String recoveryKey,
    required String locale,
    required String deviceName,
    String? inviteCode,
  }) async {
    final mine = vault.account;
    final crypto = await _anyCrypto();
    final rk = RecoveryKeyCodec(crypto).decode(recoveryKey);
    if (rk == null) throw const InvalidRecoveryKey();
    final recovery = crypto.recoveryKeys(rk);
    rk.fillRange(0, rk.length, 0);
    PasswordKeys? keys;
    SecureKey? newVaultKey;
    try {
      final String vaultId;
      final KdfParams kdf;
      final Sealed wrapPw, wrapRk;
      if (vault.status == VaultStatus.missing) {
        vaultId = VaultCrypto.newId();
        kdf = crypto.newKdfParams();
        final chosen = keys = await crypto.deriveKeys(password, kdf);
        final key = newVaultKey = crypto.newVaultKey();
        wrapPw = crypto.wrapVaultKey(chosen.keyEncryptionKey, key, vaultId);
        wrapRk = crypto.wrapVaultKeyForRecovery(recovery.wrapKey, key, vaultId);
      } else {
        keys = await _provenKeys(password);
        vaultId = vault.vaultId;
        kdf = vault.kdf;
        wrapPw = vault.wrapPw;
        wrapRk = vault.wrapForRecovery(recovery.wrapKey);
      }
      final deviceId = VaultCrypto.newId();
      final signedIn = await engine
          .serverFor(address)
          .register(
            email: email,
            locale: locale,
            vaultId: vaultId,
            kdf: kdf,
            authKey: keys.authKey.extractBytes(),
            recoveryAuthKey: recovery.authKey.extractBytes(),
            wrapPw: wrapPw,
            wrapRk: wrapRk,
            deviceId: deviceId,
            deviceName: deviceName,
            inviteCode: inviteCode,
          );
      _requireAccount(mine);
      final account = SyncAccount(
        server: address,
        email: email,
        deviceId: deviceId,
        deviceName: deviceName,
        token: signedIn.token,
      );
      if (newVaultKey == null) {
        await vault.setAccount(account, newAccount: true);
      } else {
        final ownedByVault = newVaultKey;
        newVaultKey = null;
        await vault.adopt(vaultId: vaultId, kdf: kdf, wrapPw: wrapPw, vaultKey: ownedByVault, account: account);
      }
      if (signedIn.twoFactorSetupRequired) engine.noteTwoFactorRequired(account);
    } finally {
      keys?.dispose();
      recovery.dispose();
      newVaultKey?.dispose();
    }
  }

  Future<PendingDevice?> signIn({
    required String address,
    required String email,
    required String password,
    required String deviceName,
    String? totpCode,
    bool restore = false,
  }) async {
    final server = engine.serverFor(address);
    final mine = vault.account;
    final wasOpen = vault.isUnlocked;
    final kdf = await server.prelogin(email);
    final crypto = await _anyCrypto();
    final keys = await crypto.deriveKeys(password, kdf);
    var keep = false;
    try {
      if (wasOpen && !vault.isUnlocked) throw StateError('locked while signing in');
      final held = mine?.server == address ? mine : null;
      var deviceId = mine?.deviceId ?? VaultCrypto.newId();
      Future<SigninOutcome> signin() => server.signin(
        email: email,
        authKey: keys.authKey.extractBytes(),
        deviceId: deviceId,
        deviceName: deviceName,
        totpCode: totpCode,
      );
      Future<SigninOutcome?> takeDeletionBack() async {
        try {
          return await server.restore(
            email: email,
            authKey: keys.authKey.extractBytes(),
            deviceId: deviceId,
            deviceName: deviceName,
            totpCode: totpCode,
            heldToken: held?.token,
          );
        } on SyncFailure catch (e) {
          if (e.code != 'deletion_not_scheduled') rethrow;
          return held == null ? signin() : null;
        }
      }

      final ask = restore ? takeDeletionBack : signin;
      SigninOutcome? outcome;
      try {
        outcome = await ask();
      } on SyncFailure catch (e) {
        if (e.code != 'device_revoked' || mine == null) rethrow;
        deviceId = VaultCrypto.newId();
        outcome = await ask();
      }
      _requireAccount(mine);
      switch (outcome) {
        case SigninActive(:final signedIn):
          await _open(signedIn, keys, address, email, deviceId, deviceName);
          return null;
        case SigninPending():
          keep = true;
          return PendingDevice._(this, server, address, email, deviceName, keys, outcome);
        case null:
          await vault.updateAccount(vault.account!.withEraseAt(null));
          return null;
      }
    } on SyncFailure catch (e) {
      if (e.code == 'invalid_credentials' && totpCode != null) throw const SyncFailure(401, 'invalid_totp');
      if (e.code == 'totp_required') throw const TotpRequired();
      if (e.code == 'account_deletion_scheduled' && e.eraseAt != null) throw DeletionScheduled(e.eraseAt!);
      rethrow;
    } finally {
      if (!keep) keys.dispose();
    }
  }

  Future<void> _open(
    SignedIn signedIn,
    PasswordKeys keys,
    String address,
    String email,
    String deviceId,
    String deviceName,
  ) async {
    final account = SyncAccount(
      server: address,
      email: email,
      deviceId: deviceId,
      deviceName: deviceName,
      token: signedIn.token,
    );
    if (vault.status != VaultStatus.unlocked && vault.status != VaultStatus.missing) {
      throw StateError('sign-in needs an open vault or none');
    }
    if (vault.status == VaultStatus.unlocked) {
      if (signedIn.vaultId != vault.vaultId) {
        final key = vault.crypto.unwrapVaultKey(keys.keyEncryptionKey, signedIn.wrapPw, signedIn.vaultId);
        throw DifferentVault(OtherVault._(this, account, signedIn.kdf, signedIn.wrapPw, signedIn.vaultId, key));
      }
      final passwordChangedElsewhere = !_sameSealed(signedIn.wrapPw, vault.wrapPw);
      if (passwordChangedElsewhere) {
        vault.crypto.unwrapVaultKey(keys.keyEncryptionKey, signedIn.wrapPw, signedIn.vaultId).dispose();
      }
      await vault.setAccount(
        account,
        newWrap: passwordChangedElsewhere ? (kdf: signedIn.kdf, wrapPw: signedIn.wrapPw) : null,
      );
      if (signedIn.twoFactorSetupRequired) engine.noteTwoFactorRequired(account);
      return;
    }
    final crypto = await VaultCrypto.load();
    final vaultKey = crypto.unwrapVaultKey(keys.keyEncryptionKey, signedIn.wrapPw, signedIn.vaultId);
    await vault.adopt(
      vaultId: signedIn.vaultId,
      kdf: signedIn.kdf,
      wrapPw: signedIn.wrapPw,
      vaultKey: vaultKey,
      account: account,
    );
    if (signedIn.twoFactorSetupRequired) engine.noteTwoFactorRequired(account);
  }

  static bool _sameSealed(Sealed a, Sealed b) => listEquals(a.nonce, b.nonce) && listEquals(a.ciphertext, b.ciphertext);

  Future<void> changePassword({
    required String current,
    required String newPassword,
    bool signOutOtherDevices = true,
    String? totpCode,
  }) async {
    final keys = await vault.passwordKeys(current);
    if (keys == null) throw const WrongMasterPassword();
    final crypto = vault.crypto;
    final kdf = crypto.newKdfParams();
    final next = await crypto.deriveKeys(newPassword, kdf);
    try {
      final wrapPw = vault.wrapWith(next.keyEncryptionKey);
      if (vault.account != null) {
        await _asOwner(
          totpCode,
          (server, account) => server.changePassword(
            account.token,
            currentAuthKey: keys.authKey.extractBytes(),
            kdf: kdf,
            authKey: next.authKey.extractBytes(),
            wrapPw: wrapPw,
            keepOtherDevices: !signOutOtherDevices,
            totpCode: totpCode,
          ),
        );
      }
      await vault.replaceWrap(kdf: kdf, wrapPw: wrapPw);
    } finally {
      keys.dispose();
      next.dispose();
    }
  }

  Future<T> _asOwner<T>(String? totpCode, Future<T> Function(SyncServer server, SyncAccount account) request) async {
    final account = vault.account!;
    try {
      return await request(engine.serverFor(account.server), account);
    } on SyncFailure catch (e) {
      await engine.noteRefusal(account, e);
      if (e.code == 'totp_required') throw const TotpRequired();
      if (e.code == 'invalid_credentials') {
        throw totpCode == null ? const PasswordChangedElsewhere() : const SyncFailure(401, 'invalid_totp');
      }
      rethrow;
    }
  }

  Future<PasswordKeys> _provenKeys(String password) async {
    final keys = await vault.passwordKeys(password);
    if (keys == null) throw const WrongMasterPassword();
    return keys;
  }

  Future<void> replaceRecoveryKey({required String password, required String recoveryKey, String? totpCode}) async {
    final keys = await _provenKeys(password);
    RecoveryKeys? recovery;
    try {
      final rk = RecoveryKeyCodec(vault.crypto).decode(recoveryKey);
      if (rk == null) throw const InvalidRecoveryKey();
      final next = recovery = vault.crypto.recoveryKeys(rk);
      rk.fillRange(0, rk.length, 0);
      final wrapRk = vault.wrapForRecovery(next.wrapKey);
      await _asOwner(
        totpCode,
        (server, account) => server.replaceRecoveryKey(
          account.token,
          authKey: keys.authKey.extractBytes(),
          recoveryAuthKey: next.authKey.extractBytes(),
          wrapRk: wrapRk,
          totpCode: totpCode,
        ),
      );
    } finally {
      keys.dispose();
      recovery?.dispose();
    }
  }

  Future<void> changeEmail({required String password, required String email, String? totpCode}) async {
    final keys = await _provenKeys(password);
    try {
      await _asOwner(
        totpCode,
        (server, account) =>
            server.changeEmail(account.token, authKey: keys.authKey.extractBytes(), email: email, totpCode: totpCode),
      );
    } finally {
      keys.dispose();
    }
  }

  Future<void> cancelEmailChange() => _asOwner(null, (server, account) => server.cancelEmailChange(account.token));

  Future<api.BackupOverview> backups() => _asOwner(null, (server, account) => server.backups(account.token));

  Future<api.HostKeyView> backupHostKey(String host, int port) =>
      _asOwner(null, (server, account) => server.backupHostKey(account.token, host, port));

  Future<void> addBackupDestination({
    required String password,
    required api.DestinationOptions options,
    required int keep,
    String? totpCode,
  }) async {
    final keys = await _provenKeys(password);
    try {
      await _asOwner(
        totpCode,
        (server, account) => server.addBackupDestination(
          account.token,
          authKey: keys.authKey.extractBytes(),
          totpCode: totpCode,
          options: options,
          keep: keep,
        ),
      );
    } finally {
      keys.dispose();
    }
  }

  Future<void> keepBackups(String destinationId, int keep) =>
      _asOwner(null, (server, account) => server.keepBackups(account.token, destinationId, keep));

  Future<void> removeBackupDestination(String destinationId) =>
      _asOwner(null, (server, account) => server.removeBackupDestination(account.token, destinationId));

  Future<List<api.BackupFileView>> backupFiles(String destinationId) =>
      _asOwner(null, (server, account) => server.backupFiles(account.token, destinationId));

  Future<Uint8List> backupFile(String destinationId, String fileId) =>
      _asOwner(null, (server, account) => server.backupFile(account.token, destinationId, fileId));

  Future<DateTime?> deleteAccount({required String password, required int shownDays, String? totpCode}) async {
    final account = vault.account!;
    final keys = await _provenKeys(password);
    DateTime? eraseAt;
    try {
      eraseAt = await _asOwner(
        totpCode,
        (server, account) => server.deleteAccount(
          account.token,
          authKey: keys.authKey.extractBytes(),
          shownDays: shownDays,
          totpCode: totpCode,
        ),
      );
    } on SyncFailure catch (e) {
      if (e.code != 'account_deletion_scheduled' || e.eraseAt == null) rethrow;
      eraseAt = e.eraseAt;
    } finally {
      keys.dispose();
    }
    await _keepDeletion(account, eraseAt);
    return eraseAt;
  }

  Future<void> _keepDeletion(SyncAccount account, DateTime? eraseAt) async {
    if (!vault.isUnlocked) {
      vault.whenUnlocked().then((_) => _keepDeletion(account, eraseAt)).ignore();
    } else if (eraseAt != null) {
      await engine.noteErasure(account, eraseAt);
    } else if (account.isSameSignIn(vault.account)) {
      await vault.setAccount(null);
    }
  }

  Future<void> recover({
    required String address,
    required String email,
    required String recoveryKey,
    required String newPassword,
    required String deviceName,
    required Future<bool> Function(DateTime eraseAt) keepAccount,
    String? totpCode,
  }) async {
    final crypto = await _anyCrypto();
    final rk = RecoveryKeyCodec(crypto).decode(recoveryKey);
    if (rk == null) throw const InvalidRecoveryKey();
    final recovery = crypto.recoveryKeys(rk);
    rk.fillRange(0, rk.length, 0);
    PasswordKeys? next;
    SecureKey? vaultKey;
    try {
      final server = engine.serverFor(address);
      final rak = recovery.authKey.extractBytes();
      Future<T> withCode<T>(Future<T> Function() request) async {
        try {
          return await request();
        } on SyncFailure catch (e) {
          if (e.code == 'totp_required') throw const TotpRequired();
          if (e.code == 'recovery_failed' && totpCode != null) throw const SyncFailure(401, 'invalid_totp');
          rethrow;
        }
      }

      final (:vaultId, :wrapRk, :eraseAt) = await withCode(() => server.startRecovery(email, rak, totpCode: totpCode));
      if (vault.status != VaultStatus.missing && vault.status != VaultStatus.loading && vaultId != vault.vaultId) {
        throw const DifferentVault();
      }
      try {
        vaultKey = crypto.unwrapVaultKeyForRecovery(recovery.wrapKey, wrapRk, vaultId);
      } on DecryptionFailed {
        throw const SyncFailure(401, 'recovery_failed');
      }
      if (eraseAt != null && !await keepAccount(eraseAt)) throw DeletionScheduled(eraseAt);
      final kdf = crypto.newKdfParams();
      final chosen = next = await crypto.deriveKeys(newPassword, kdf);
      final wrapPw = crypto.wrapVaultKey(chosen.keyEncryptionKey, vaultKey, vaultId);
      final deviceId = VaultCrypto.newId();
      final signedIn = await withCode(
        () => server.completeRecovery(
          email: email,
          recoveryAuthKey: rak,
          kdf: kdf,
          authKey: chosen.authKey.extractBytes(),
          wrapPw: wrapPw,
          deviceId: deviceId,
          deviceName: deviceName,
          totpCode: totpCode,
        ),
      );
      final ownedByVault = vaultKey;
      vaultKey = null;
      final account = SyncAccount(
        server: address,
        email: email,
        deviceId: deviceId,
        deviceName: deviceName,
        token: signedIn.token,
      );
      await vault.recover(vaultId: vaultId, kdf: kdf, wrapPw: wrapPw, vaultKey: ownedByVault, account: account);
      if (signedIn.twoFactorSetupRequired) engine.noteTwoFactorRequired(account);
    } finally {
      recovery.dispose();
      next?.dispose();
      vaultKey?.dispose();
    }
  }

  Future<TotpSetup> startTwoFactor([SyncAccount? of]) {
    final account = of ?? vault.account!;
    return engine.serverFor(account.server).startTotp(account.token);
  }

  Future<void> confirmTwoFactor(String code, [SyncAccount? of]) {
    final account = of ?? vault.account!;
    return engine.serverFor(account.server).confirmTotp(account.token, code.replaceAll(' ', ''));
  }

  Future<void> disableTwoFactor(String code) {
    final account = vault.account!;
    return engine.serverFor(account.server).disableTotp(account.token, code.replaceAll(' ', ''));
  }

  Future<void> signOutOtherDevices() async {
    final account = vault.account!;
    final server = engine.serverFor(account.server);
    try {
      return await server.revokeOthers(account.token);
    } on SyncFailure catch (e) {
      if (!e.missingOnServer) rethrow;
    }
    final view = await server.account(account.token);
    SyncFailure? failure;
    for (final device in view.devices) {
      if (device.current || device.status == api.DeviceViewStatusEnum.revoked) continue;
      try {
        await server.revoke(account.token, device.id);
      } on SyncFailure catch (e) {
        failure = e;
      }
    }
    if (failure != null) throw failure;
  }

  /// Removes this device from the account and forgets the account here.
  /// The vault stays on the device.
  Future<void> signOut() async {
    final account = vault.account;
    if (account == null) return;
    try {
      await engine.serverFor(account.server).revoke(account.token, account.deviceId);
    } on SyncFailure {
      // Already removed, or the server is away: forget it here either way.
    }
    await vault.setAccount(null);
  }
}
