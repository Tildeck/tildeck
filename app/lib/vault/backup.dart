import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show SecureKey;

import 'models.dart';
import 'vault.dart';
import 'vault_crypto.dart';

/// An encrypted backup of the vault in one file, for keeping or moving
/// without a sync server. It holds the records as the vault stores them
/// (encrypted with the vault key) and the vault key wrapped under the
/// master password, as the vault file does; never this device's account,
/// its token, or biometric unlock.
const backupFormat = 'tildeck-backup';
const backupVersion = 1;

String exportBackup(PersonalVault vault) => const JsonEncoder.withIndent(' ').convert({
  'format': backupFormat,
  'version': backupVersion,
  'vault_id': vault.vaultId,
  'kdf': vault.kdf.toJson(),
  'wrap_pw': vault.wrapPw.toJson(),
  'records': [for (final record in vault.recordsForBackup) record.toJson()],
});

/// Why a backup could not be read.
enum BackupProblem { notABackup, newerVersion, wrongPassword }

class BackupException implements Exception {
  const BackupException(this.problem);
  final BackupProblem problem;
}

Future<List<VaultEntry>> readBackup(String text, String password, VaultCrypto crypto) async {
  final (:vaultId, :kdf, :wrapPw, :records) = _parse(() => jsonDecode(text));
  final keys = await crypto.deriveKeys(password, kdf);
  final SecureKey vaultKey;
  try {
    vaultKey = crypto.unwrapVaultKey(keys.keyEncryptionKey, wrapPw, vaultId);
  } on DecryptionFailed {
    throw const BackupException(BackupProblem.wrongPassword);
  } finally {
    keys.dispose();
  }
  try {
    return [
      for (final json in records)
        if (_recordIn(json) case final record?)
          if (_open(crypto, vaultKey, vaultId, record) case final entry? when entry is! EntryOfOneAccount) entry,
    ];
  } finally {
    vaultKey.dispose();
  }
}

({List<VaultEntry> entries, int unreadable}) readOwnBackup(PersonalVault vault, Uint8List bytes) {
  final (:vaultId, kdf: _, wrapPw: _, :records) = _parse(() => utf8.decoder.fuse(json.decoder).convert(bytes));
  if (vaultId != vault.vaultId) throw const BackupException(BackupProblem.notABackup);
  final entries = [
    for (final json in records)
      if (_recordIn(json) case final record?) ?vault.openBackedUp(record),
  ];
  return (entries: entries, unreadable: records.length - entries.length);
}

({String vaultId, KdfParams kdf, Sealed wrapPw, List<Map<String, dynamic>> records}) _parse(Object? Function() read) {
  try {
    final j = read() as Map<String, dynamic>;
    if (j['format'] != backupFormat) throw const BackupException(BackupProblem.notABackup);
    if ((j['version'] as int? ?? 0) > backupVersion) throw const BackupException(BackupProblem.newerVersion);
    return (
      vaultId: j['vault_id'] as String,
      kdf: KdfParams.fromJson(j['kdf'] as Map<String, dynamic>),
      wrapPw: Sealed.fromJson(j['wrap_pw'] as Map<String, dynamic>),
      records: [
        for (final r in (j['records'] as List).cast<Map<String, dynamic>>())
          if (r['deleted'] != true) r,
      ],
    );
  } on BackupException {
    rethrow;
  } catch (_) {
    throw const BackupException(BackupProblem.notABackup);
  }
}

StoredRecord? _recordIn(Map<String, dynamic> json) {
  try {
    return StoredRecord.fromJson(json);
  } catch (_) {
    return null;
  }
}

VaultEntry? _open(VaultCrypto crypto, SecureKey key, String vaultId, StoredRecord record) {
  final sealed = record.sealed;
  if (sealed == null) return null;
  try {
    final plain = crypto.decryptRecord(key, vaultId, record.id, record.version, sealed);
    final doc = jsonDecode(utf8.decode(plain));
    plain.fillRange(0, plain.length, 0);
    if (doc is! Map<String, dynamic>) return null;
    final type = doc['type'], data = doc['data'], schema = doc['v'];
    if (type is! String || data is! Map<String, dynamic>) return null;
    return VaultEntry.fromJson(record.id, type, data, schema: schema is int ? schema : VaultEntry.currentSchema);
  } on DecryptionFailed {
    return null;
  } on FormatException {
    return null;
  }
}

Future<({int added, int kept})> importBackup(PersonalVault vault, List<VaultEntry> entries) async {
  final added = await vault.addAllOrNone(entries);
  return (added: added, kept: entries.length - added);
}

/// "tildeck-backup-2026-10-02.json"
String backupFileName(DateTime now) =>
    'tildeck-backup-${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.json';
