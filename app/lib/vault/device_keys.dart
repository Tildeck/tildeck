import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../one_at_a_time.dart';
import '../platform/biometric.dart';
import '../platform/device_key_chips.dart';
import '../settings/device_settings.dart';
import '../ssh/keys.dart';
import '../ssh/private_keys.dart';
import '../ssh/signer.dart';
import '../ssh/ssh_connector.dart' show ConnectProblem;
import '../sync/account_service.dart';
import 'models.dart';
import 'vault.dart';
import 'when_unlocked.dart';

enum DeviceKeyState { here, lost, elsewhere, unavailable }

class DeviceKeys {
  DeviceKeys._(this.vault, this._chips, this._settings);

  factory DeviceKeys.attach(Vault vault, DeviceKeyChips? chips, DeviceSettingsStore settings) {
    final keys = _ofVault[vault] = DeviceKeys._(vault, chips, settings);
    vault.addListener(keys._vaultChanged);
    keys._vaultChanged();
    return keys;
  }

  static DeviceKeys of(Vault vault) => _ofVault[vault] ??= DeviceKeys._(vault, null, DeviceSettingsStore());

  static final _ofVault = Expando<DeviceKeys>();

  final Vault vault;
  final DeviceKeyChips? _chips;
  final DeviceSettingsStore _settings;
  final _changes = OneAtATime();

  bool _supported = false;
  bool get supported => _supported;

  VaultStatus? _status;
  String? _vaultId;

  Map<String, String> get _recordOfChipKey => _settings.value.deviceKeys;

  @visibleForTesting
  Future<void> idle() => _changes.run(() async {});

  void detach() => vault.removeListener(_vaultChanged);

  Future<void> checkSupport() async => _supported = await _chips?.supported() ?? false;

  void _vaultChanged() {
    final before = (_status, _vaultId);
    final status = _status = vault.status;
    if (status == VaultStatus.missing && (before.$1 == VaultStatus.locked || before.$1 == VaultStatus.unlocked)) {
      unawaited(_changes.run(_destroyAll));
    }
    if (status != VaultStatus.unlocked) return;
    _vaultId = vault.vaultId;
    if (before == (status, _vaultId)) return;
    checkSupport().ignore();
    unawaited(_changes.run(_destroyDeleted));
  }

  Future<KeyEntry> create(String name) => _changes.run(() async {
    final chips = _chips!;
    final chipId = vault.newId(), recordId = vault.newId(), vaultId = vault.vaultId;
    await _remember({chipId: recordId});
    try {
      final spki = await biometricPrompts.run(() => chips.create(chipId));
      if (!vault.isUnlocked || vault.vaultId != vaultId) throw StateError('another vault');
      final info = KeyInfo.ofBlob(sshKeyBlob(spki), name);
      final entry = KeyEntry(
        id: recordId,
        name: name,
        deviceKey: DeviceKey(id: chipId, device: vault.account?.deviceName ?? AccountService.defaultDeviceName()),
        keyType: info.type,
        fingerprint: info.fingerprint,
        publicKey: info.publicKey,
      );
      await vault.putAllOrNone([entry]);
      return entry;
    } catch (_) {
      await _destroy(chipId);
      rethrow;
    }
  });

  Future<DeviceKeyState> stateOf(KeyEntry key) async {
    final id = key.deviceKey!.id;
    await _settings.loaded;
    final state = await _chips?.stateOf(id) ?? ChipKeyState.missing;
    switch (state) {
      case ChipKeyState.here:
        await _remember({id: key.id}).catchError((_) {});
        return DeviceKeyState.here;
      case ChipKeyState.missing:
        return _recordOfChipKey.containsKey(id) ? DeviceKeyState.lost : DeviceKeyState.elsewhere;
      case ChipKeyState.invalidated:
        return DeviceKeyState.lost;
      case ChipKeyState.unavailable:
        return DeviceKeyState.unavailable;
    }
  }

  Future<List<KeyEntry>> keysHere({required int atMost}) async {
    final here = <KeyEntry>[];
    for (final key in vault.keys.where((key) => key.deviceKey != null)) {
      if (here.length == atMost) break;
      if (await stateOf(key) == DeviceKeyState.here) here.add(key);
    }
    return here;
  }

  Future<int> countHere() async {
    await _settings.loaded;
    final states = await Future.wait([
      for (final id in _recordOfChipKey.keys) _chips?.stateOf(id) ?? Future.value(ChipKeyState.missing),
    ]);
    return states.where((state) => state == ChipKeyState.here).length;
  }

  ExternalSigner signer(KeyEntry key, BiometricPromptText Function(String server) promptFor) =>
      _DeviceKeySigner(this, key, promptFor);

  Future<Uint8List> _sign(KeyEntry key, SignRequest request, BiometricPromptText text) async {
    final chips = _chips!;
    var closed = false, prompting = false;
    final closing = request.closed.then((_) => closed = true);
    await Future.any([vault.whenUnlocked(), closing]);

    bool wanted() => !closed && vault.isUnlocked;
    void stopWhenUnwanted() {
      if (prompting && !wanted()) chips.cancelPrompt().ignore();
    }

    vault.addListener(stopWhenUnwanted);
    closing.then((_) => stopWhenUnwanted()).ignore();
    try {
      final raw = await biometricPrompts.run(() async {
        if (!wanted()) return null;
        prompting = true;
        return chips.sign(key.deviceKey!.id, request.data, text).whenComplete(() => prompting = false);
      });
      if (raw == null || !wanted()) throw const SignerException(ConnectProblem.keyNotConfirmed);
      return sshSignature(key.keyType!, raw);
    } on BiometricException catch (e) {
      throw SignerException(switch (e.failure) {
        BiometricFailure.invalidated => ConnectProblem.keyGone,
        BiometricFailure.unavailable => ConnectProblem.keyUnavailable,
        BiometricFailure.cancelled ||
        BiometricFailure.interrupted ||
        BiometricFailure.failed => ConnectProblem.keyNotConfirmed,
      });
    } finally {
      vault.removeListener(stopWhenUnwanted);
    }
  }

  Future<void> _destroyDeleted() async {
    await _settings.loaded;
    if (!vault.isUnlocked) return;
    await _remember({
      for (final key in vault.keys)
        if (key.deviceKey case DeviceKey(:final id) when _recordOfChipKey.containsKey(id)) id: key.id,
    }).catchError((_) {});
    for (final chipId in _recordOfChipKey.keys.toList()) {
      if (_isDeleted(chipId)) await _destroy(chipId);
    }
  }

  bool _isDeleted(String chipId) {
    final recordId = _recordOfChipKey[chipId];
    return vault.isUnlocked &&
        recordId != null &&
        vault.isDeletedForSure(recordId) &&
        !vault.keys.any((key) => key.deviceKey?.id == chipId);
  }

  Future<void> _destroyAll() async {
    await _settings.loaded;
    for (final chipId in _recordOfChipKey.keys.toList()) {
      await _removeFromChip(chipId);
    }
  }

  Future<void> _destroy(String chipId) async {
    if (!await _removeFromChip(chipId)) return;
    await _settings
        .updateOnceWritten((now) => now.copyWith(deviceKeys: {...now.deviceKeys}..remove(chipId)))
        .catchError((_) {});
  }

  Future<bool> _removeFromChip(String chipId) async {
    try {
      await _chips?.remove(chipId);
      return true;
    } on BiometricException {
      return false;
    }
  }

  Future<void> _remember(Map<String, String> recordOfChipKey) =>
      _settings.updateOnceWritten((now) => now.copyWith(deviceKeys: {...now.deviceKeys, ...recordOfChipKey}));
}

class _DeviceKeySigner implements ExternalSigner {
  const _DeviceKeySigner(this._keys, this._key, this._promptFor);

  final DeviceKeys _keys;
  final KeyEntry _key;
  final BiometricPromptText Function(String server) _promptFor;

  @override
  String get publicKey => _key.publicKey!;

  @override
  String? get certificate => _key.certificate;

  @override
  Future<Uint8List> sign(SignRequest request) => _keys._sign(_key, request, _promptFor(request.server));
}
