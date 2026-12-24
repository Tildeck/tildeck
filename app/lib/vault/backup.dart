import 'dart:convert';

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

/// The file's text. The vault must be unlocked.
String exportBackup(Vault vault) => const JsonEncoder.withIndent(' ').convert({
  'format': backupFormat,
  'version': backupVersion,
  'vault_id': vault.vaultId,
  'kdf': vault.kdf.toJson(),
  'wrap_pw': vault.wrapPw.toJson(),
  'records': [
    for (final r in vault.storedRecords)
      if (!r.deleted && r.sealed != null) r.toJson(),
  ],
});

/// Why a backup could not be read.
enum BackupProblem { notABackup, newerVersion, wrongPassword }

class BackupException implements Exception {
  const BackupException(this.problem);
  final BackupProblem problem;
}

Future<List<VaultEntry>> readBackup(String text, String password, VaultCrypto crypto) async {
  final (:vaultId, :kdf, :wrapPw, :records) = _parse(text);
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
    return [for (final record in records) ?_open(crypto, vaultKey, vaultId, record)];
  } finally {
    vaultKey.dispose();
  }
}

({String vaultId, KdfParams kdf, Sealed wrapPw, List<StoredRecord> records}) _parse(String text) {
  try {
    final j = jsonDecode(text) as Map<String, dynamic>;
    if (j['format'] != backupFormat) throw const BackupException(BackupProblem.notABackup);
    if ((j['version'] as int? ?? 0) > backupVersion) throw const BackupException(BackupProblem.newerVersion);
    return (
      vaultId: j['vault_id'] as String,
      kdf: KdfParams.fromJson(j['kdf'] as Map<String, dynamic>),
      wrapPw: Sealed.fromJson(j['wrap_pw'] as Map<String, dynamic>),
      records: [
        for (final r in (j['records'] as List).cast<Map<String, dynamic>>())
          if (r['deleted'] != true) StoredRecord.fromJson(r),
      ],
    );
  } on BackupException {
    rethrow;
  } catch (_) {
    throw const BackupException(BackupProblem.notABackup);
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

/// Adds [entries] to the vault: those it does not have yet. What it has is
/// kept as it is, never overwritten by an older copy.
Future<({int added, int kept})> importBackup(Vault vault, List<VaultEntry> entries) async {
  final fresh = [
    for (final entry in entries)
      if (vault.entry<VaultEntry>(entry.id) == null) entry,
  ];
  if (fresh.isNotEmpty) await vault.putAllOrNone(fresh);
  return (added: fresh.length, kept: entries.length - fresh.length);
}

/// "tildeck-backup-2026-10-02.json"
String backupFileName(DateTime now) =>
    'tildeck-backup-${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.json';
