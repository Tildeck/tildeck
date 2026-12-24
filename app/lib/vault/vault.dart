import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart';

import 'entry_merge.dart';
import 'models.dart';
import 'vault_crypto.dart';
import 'vault_lock_file.dart';

enum VaultStatus { loading, missing, locked, unlocked, unreadable }

enum VaultProblem { damaged, newerVersion, openElsewhere }

/// One record as stored: everything but the ciphertext is visible metadata.
class StoredRecord {
  const StoredRecord({
    required this.id,
    required this.version,
    this.deleted = false,
    this.sealed,
    this.dirty = false,
    this.synced = false,
  });

  final String id;

  /// A record changed on this device is one version above the last version
  /// the server accepted, and stays there, however often it is edited,
  /// until the server accepts it: the server takes only the next version.
  final int version;

  /// A tombstone: the record was deleted and keeps no content, so the
  /// deletion reaches other devices.
  final bool deleted;
  final Sealed? sealed;

  /// Changed on this device and not yet accepted by the sync server.
  final bool dirty;

  /// The server has had this record: it accepted a version of it, or this
  /// device pulled it. A server that later says it never had it, or has an
  /// older version than it accepted, went back (docs/security-model.md,
  /// "Sync").
  final bool synced;

  StoredRecord copyWith({bool? dirty, bool? synced}) => StoredRecord(
    id: id,
    version: version,
    deleted: deleted,
    sealed: sealed,
    dirty: dirty ?? this.dirty,
    synced: synced ?? this.synced,
  );

  /// The same stored content: the same version and the same ciphertext.
  bool sameAs(StoredRecord other) =>
      version == other.version &&
      deleted == other.deleted &&
      listEquals(sealed?.nonce, other.sealed?.nonce) &&
      listEquals(sealed?.ciphertext, other.sealed?.ciphertext);

  Map<String, Object?> toJson() => {
    'id': id,
    'version': version,
    'deleted': deleted,
    ...?sealed?.toJson(),
    'dirty': dirty,
    'synced': synced,
  };

  static StoredRecord fromJson(Map<String, dynamic> j, {bool dirtyByDefault = false}) => StoredRecord(
    id: j['id'] as String,
    version: j['version'] as int,
    deleted: j['deleted'] as bool? ?? false,
    sealed: j['ct'] == null ? null : Sealed.fromJson(j),
    dirty: j['dirty'] as bool? ?? dirtyByDefault,
    // Files from before kept no flag: a record not dirty was accepted or
    // pulled, and one above version 1 was accepted at the version below.
    // A format 1 file (dirtyByDefault) was never synced.
    synced: j['synced'] as bool? ?? (!dirtyByDefault && (!(j['dirty'] as bool? ?? false) || (j['version'] as int) > 1)),
  );
}

/// This device's sync account: kept in the vault file, sealed under the
/// vault key, and never synced.
class SyncAccount {
  const SyncAccount({
    required this.server,
    required this.email,
    required this.deviceId,
    required this.deviceName,
    required this.token,
  });

  /// The server's base address.
  final String server;
  final String email;
  final String deviceId;
  final String deviceName;

  /// The device token: the bearer for every request.
  final String token;

  Map<String, Object> toJson() => {
    'server': server,
    'email': email,
    'device_id': deviceId,
    'device_name': deviceName,
    'token': token,
  };

  static SyncAccount fromJson(Map<String, dynamic> j) => SyncAccount(
    server: j['server'] as String,
    email: j['email'] as String,
    deviceId: j['device_id'] as String,
    deviceName: j['device_name'] as String,
    token: j['token'] as String,
  );
}

/// The local vault (docs/security-model.md, "The vault on a device"). It
/// stores only the wrapped vault key and encrypted records; the vault key
/// exists in memory only while the vault is unlocked.
class Vault extends ChangeNotifier {
  /// [crypto] resolves once, the first time the vault needs it: loading
  /// libsodium is asynchronous.
  Vault({required Future<VaultCrypto> crypto, required this.resolveFile, DateTime Function()? clock})
    : _cryptoFuture = crypto,
      _clock = clock ?? DateTime.now;

  final Future<VaultCrypto> _cryptoFuture;
  VaultCrypto? _crypto;

  /// Available once the vault is created or unlocked.
  VaultCrypto get crypto => _crypto!;

  /// Finds the vault file on first use.
  final Future<File> Function() resolveFile;
  final DateTime Function() _clock;

  /// 2 added sync state: the dirty flag per record, the pull cursor, and
  /// the sealed account. A format 1 file loads as never synced.
  static const formatVersion = 2;

  VaultStatus status = VaultStatus.loading;

  VaultProblem? problem;

  File? _file;
  String? _vaultId;
  KdfParams? _kdf;
  Sealed? _wrapPw;
  final _records = <String, StoredRecord>{};
  int _cursor = 0;
  Sealed? _sealedAccount;
  SyncAccount? _account;

  Sealed? _sealedLastAccount;

  /// Biometric unlock on this device: `wrap_bio`, and on Android `BK` as
  /// the Keystore encrypted it (its GCM nonce and ciphertext). Never synced.
  Sealed? _wrapBio;
  Sealed? _protectedBio;

  SecureKey? _vaultKey;
  final _entries = <String, VaultEntry>{};

  /// Records that failed to decrypt at unlock or when pulled: changed on
  /// disk, damaged, or not from this vault. They are kept untouched and
  /// reported, never silently dropped.
  final damaged = <String>[];

  Future<void> _writes = Future.value();

  final _lockFile = VaultLockFile();

  Future<File> get _vaultFile async => _file ??= await resolveFile();

  Future<void> load() async {
    VaultProblem? found;
    try {
      final file = await _vaultFile;
      if (!await _lockFile.take(file)) {
        found = VaultProblem.openElsewhere;
      } else {
        await _removeUnfinishedWrites(file);
        if (await file.exists()) {
          found = _read(await file.readAsString());
          status = VaultStatus.locked;
        } else {
          _forgetContents();
          status = VaultStatus.missing;
        }
      }
    } catch (_) {
      found = VaultProblem.damaged;
    }
    problem = found;
    if (found != null) status = VaultStatus.unreadable;
    notifyListeners();
  }

  VaultProblem? _read(String text) {
    final j = jsonDecode(text) as Map<String, dynamic>;
    final format = j['format'];
    if (format is int && format > formatVersion) return VaultProblem.newerVersion;
    if (format != 1 && format != formatVersion) throw const FormatException('not a vault file');
    Sealed? sealed(Object? value) => value == null ? null : Sealed.fromJson(value as Map<String, dynamic>);
    final bio = j['biometric'] as Map<String, dynamic>?;
    final vaultId = j['vault_id'] as String;
    final kdf = KdfParams.fromJson(j['kdf'] as Map<String, dynamic>);
    final wrapPw = sealed(j['wrap_pw'])!;
    final cursor = j['cursor'] as int? ?? 0;
    final account = sealed(j['account']), lastAccount = sealed(j['last_account']);
    final wrapBio = bio == null ? null : sealed(bio['wrap_bio'])!;
    final protectedBio = sealed(bio?['protected_key']);
    final records = [
      for (final r in j['records'] as List)
        StoredRecord.fromJson(r as Map<String, dynamic>, dirtyByDefault: format == 1),
    ];
    _vaultId = vaultId;
    _kdf = kdf;
    _wrapPw = wrapPw;
    _cursor = cursor;
    _sealedAccount = account;
    _sealedLastAccount = lastAccount;
    _wrapBio = wrapBio;
    _protectedBio = protectedBio;
    _records
      ..clear()
      ..addEntries(records.map((r) => MapEntry(r.id, r)));
    return null;
  }

  void _forgetContents() {
    _vaultId = null;
    _kdf = null;
    _wrapPw = null;
    _cursor = 0;
    _sealedAccount = _sealedLastAccount = null;
    _account = null;
    _wrapBio = _protectedBio = null;
    _records.clear();
    _entries.clear();
    damaged.clear();
    serverBehind.clear();
  }

  Future<String> setAside() async {
    if (status != VaultStatus.unreadable || problem != VaultProblem.damaged) throw StateError('the vault is readable');
    final file = await _vaultFile;
    final stamp = _clock().toUtc().toIso8601String().replaceAll(RegExp(r'[^0-9]'), '').substring(0, 14);
    final kept = await file.rename('${file.path}.damaged-$stamp');
    await load();
    return kept.path;
  }

  Future<void> erase() async {
    if (status != VaultStatus.locked && status != VaultStatus.unlocked) throw StateError('no vault to erase');
    _finishEditing();
    _vaultKey?.dispose();
    _vaultKey = null;
    _forgetContents();
    status = VaultStatus.missing;
    final deletion = _writes.catchError((Object _) {}).then((_) async {
      final file = await _vaultFile;
      if (await file.exists()) await file.delete();
    });
    _writes = deletion;
    try {
      await deletion;
    } catch (_) {
      await load();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> create(String password, {Iterable<VaultEntry> entries = const []}) async {
    assert(status == VaultStatus.missing);
    final crypto = _crypto ??= await _cryptoFuture;
    final kdf = crypto.newKdfParams();
    final vaultId = VaultCrypto.newId();
    final keys = await crypto.deriveKeys(password, kdf);
    final vaultKey = crypto.newVaultKey();
    final Sealed wrapPw;
    try {
      wrapPw = crypto.wrapVaultKey(keys.keyEncryptionKey, vaultKey, vaultId);
    } finally {
      keys.dispose();
    }
    _forgetContents();
    _vaultId = vaultId;
    _kdf = kdf;
    _wrapPw = wrapPw;
    _vaultKey = vaultKey;
    for (final entry in entries) {
      _records[entry.id] = _sealEntry(entry, 1);
      _entries[entry.id] = entry;
    }
    try {
      await _save();
    } catch (_) {
      _vaultKey = null;
      vaultKey.dispose();
      _forgetContents();
      rethrow;
    }
    status = VaultStatus.unlocked;
    notifyListeners();
  }

  /// Creates this device's vault from an existing synced vault, whose key
  /// the caller unwrapped with the master password, and unlocks it. The
  /// records arrive with the first pull. Only when this device has no vault:
  /// adopting replaces the vault file, so over an existing vault it would
  /// destroy that vault's records.
  Future<void> adopt({
    required String vaultId,
    required KdfParams kdf,
    required Sealed wrapPw,
    required SecureKey vaultKey,
    required SyncAccount account,
  }) async {
    if (status != VaultStatus.missing) throw StateError('adopt over an existing vault');
    _crypto ??= await _cryptoFuture;
    _forgetContents();
    _vaultId = vaultId;
    _kdf = kdf;
    _wrapPw = wrapPw;
    _vaultKey = vaultKey;
    _setAccount(account);
    await _save();
    status = VaultStatus.unlocked;
    notifyListeners();
  }

  Future<({int added, int already})> switchTo({
    required String vaultId,
    required KdfParams kdf,
    required Sealed wrapPw,
    required SecureKey vaultKey,
    required SyncAccount account,
    required Iterable<StoredRecord> records,
    required int cursor,
    required bool bringEntries,
  }) async {
    final oldKey = _requireUnlocked();
    _finishEditing();
    final mine = _entries.values.toList();
    final restore = _snapshotContents();

    _forgetContents();
    _vaultId = vaultId;
    _kdf = kdf;
    _wrapPw = wrapPw;
    _vaultKey = vaultKey;
    _cursor = cursor;
    try {
      _setAccount(account);
      for (final record in records) {
        _records[record.id] = record.copyWith(dirty: false, synced: true);
      }
      _openRecords(vaultKey);
      final merge = mergeEntries(
        mine: bringEntries ? mine : const [],
        theirs: _entries.values,
        taken: _records.keys.toSet(),
        newId: newId,
      );
      for (final entry in merge.add) {
        _records[entry.id] = _sealEntry(entry, 1);
        _entries[entry.id] = entry;
      }
      await _save();
      oldKey.dispose();
      notifyListeners();
      return (added: merge.add.length, already: merge.already);
    } catch (_) {
      restore();
      _vaultKey = oldKey;
      notifyListeners();
      rethrow;
    }
  }

  void Function() _snapshotContents() {
    final (vaultId, kdf, wrapPw, cursor) = (_vaultId, _kdf, _wrapPw, _cursor);
    final (sealedAccount, sealedLastAccount, account) = (_sealedAccount, _sealedLastAccount, _account);
    final (wrapBio, protectedBio) = (_wrapBio, _protectedBio);
    final (records, entries) = (Map.of(_records), Map.of(_entries));
    final (damagedIds, behindIds) = (List.of(damaged), Set.of(serverBehind));
    return () {
      _forgetContents();
      _vaultId = vaultId;
      _kdf = kdf;
      _wrapPw = wrapPw;
      _cursor = cursor;
      _sealedAccount = sealedAccount;
      _sealedLastAccount = sealedLastAccount;
      _account = account;
      _wrapBio = wrapBio;
      _protectedBio = protectedBio;
      _records.addAll(records);
      _entries.addAll(entries);
      damaged.addAll(damagedIds);
      serverBehind.addAll(behindIds);
    };
  }

  /// False for a wrong password; nothing else distinguishes it.
  Future<bool> unlock(String password) async {
    assert(status == VaultStatus.locked);
    final crypto = _crypto ??= await _cryptoFuture;
    final keys = await crypto.deriveKeys(password, _kdf!);
    final SecureKey vaultKey;
    try {
      vaultKey = crypto.unwrapVaultKey(keys.keyEncryptionKey, _wrapPw!, _vaultId!);
    } on DecryptionFailed {
      return false;
    } finally {
      keys.dispose();
    }
    _openWith(vaultKey);
    return true;
  }

  /// Decrypts every entry and this device's account with [vaultKey], and
  /// marks the vault unlocked.
  void _openWith(SecureKey vaultKey) {
    _openRecords(vaultKey);
    _account = null;
    if (_sealedAccount != null) {
      try {
        final plain = crypto.decryptLocal(vaultKey, _vaultId!, _sealedAccount!);
        _account = SyncAccount.fromJson(jsonDecode(utf8.decode(plain)) as Map<String, dynamic>);
        plain.fillRange(0, plain.length, 0);
      } catch (_) {
        // A changed account section costs this device only its sign-in.
        _sealedAccount = null;
      }
    }
    _vaultKey = vaultKey;
    status = VaultStatus.unlocked;
    notifyListeners();
  }

  void _openRecords(SecureKey vaultKey) {
    _entries.clear();
    damaged.clear();
    for (final record in _records.values) {
      if (record.deleted || record.sealed == null) continue;
      final entry = _entryOf(record.id, _decrypt(record, vaultKey));
      if (entry == null) {
        damaged.add(record.id);
      } else {
        _entries[record.id] = entry;
      }
    }
  }

  /// Opens the vault after recovery: the vault key came from the recovery
  /// key, and [kdf] and [wrapPw] belong to the new master password. A vault
  /// already on this device must be the same vault; with none, it is
  /// created from the account, as at sign-in.
  Future<void> recover({
    required String vaultId,
    required KdfParams kdf,
    required Sealed wrapPw,
    required SecureKey vaultKey,
    required SyncAccount account,
  }) async {
    if (status == VaultStatus.missing) {
      return adopt(vaultId: vaultId, kdf: kdf, wrapPw: wrapPw, vaultKey: vaultKey, account: account);
    }
    if (vaultId != _vaultId) throw StateError('a different vault');
    _crypto ??= await _cryptoFuture;
    if (status == VaultStatus.unlocked) {
      _vaultKey?.dispose();
      _vaultKey = null;
    }
    _kdf = kdf;
    _wrapPw = wrapPw;
    // The recovery key was used: biometric unlock is turned on again with
    // the new master password.
    _wrapBio = _protectedBio = null;
    _openWith(vaultKey);
    _setAccount(account);
    await _save();
    notifyListeners();
  }

  /// The vault key sealed under another key-encryption key: the `wrap_pw`
  /// of a new master password.
  Sealed wrapWith(SecureKey keyEncryptionKey) => crypto.wrapVaultKey(keyEncryptionKey, _requireUnlocked(), _vaultId!);

  /// Replaces the master password's parameters and wrapped key, after the
  /// caller checked that [wrapPw] holds this vault's key: a password change
  /// here or on another device.
  Future<void> replaceWrap({required KdfParams kdf, required Sealed wrapPw}) async {
    _requireUnlocked();
    _kdf = kdf;
    _wrapPw = wrapPw;
    // A new master password: biometric unlock is turned on again with it.
    _wrapBio = _protectedBio = null;
    notifyListeners();
    await _save();
  }

  /// Whether this device can unlock the vault with biometrics.
  bool get biometricEnabled => _wrapBio != null;

  /// On Android, `BK` as the Keystore encrypted it; null elsewhere.
  Sealed? get biometricProtectedKey => _protectedBio;

  /// Stores `wrap_bio` under [bk], and on Android the Keystore's [protectedKey].
  Future<void> enableBiometric(SecureKey bk, {Sealed? protectedKey}) async {
    final vaultKey = _requireUnlocked();
    _wrapBio = crypto.wrapVaultKeyForBiometric(bk, vaultKey, _vaultId!);
    _protectedBio = protectedKey;
    notifyListeners();
    await _save();
  }

  /// Forgets biometric unlock on this device, locked or not.
  Future<void> disableBiometric() async {
    if (_wrapBio == null) return;
    _wrapBio = _protectedBio = null;
    notifyListeners();
    await _save();
  }

  /// False when [bk] does not open `wrap_bio`: the master password is
  /// needed then.
  Future<bool> unlockWithBiometric(SecureKey bk) async {
    assert(status == VaultStatus.locked);
    final wrapped = _wrapBio;
    if (wrapped == null) return false;
    final crypto = _crypto ??= await _cryptoFuture;
    final SecureKey vaultKey;
    try {
      vaultKey = crypto.unwrapVaultKeyForBiometric(bk, wrapped, _vaultId!);
    } on DecryptionFailed {
      return false;
    }
    _openWith(vaultKey);
    return true;
  }

  final beforeClosing = <VoidCallback>{};

  void _finishEditing() {
    for (final finish in beforeClosing.toList()) {
      finish();
    }
  }

  /// Forgets the vault key and every decrypted entry.
  void lock() {
    if (status != VaultStatus.unlocked) return;
    _finishEditing();
    _vaultKey?.dispose();
    _vaultKey = null;
    _entries.clear();
    _account = null;
    status = VaultStatus.locked;
    notifyListeners();
  }

  String newId() => VaultCrypto.newId();

  Iterable<T> _of<T extends VaultEntry>() => _entries.values.whereType<T>();
  List<HostEntry> get hosts =>
      _of<HostEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  List<IdentityEntry> get identities => _of<IdentityEntry>().toList()..sort((a, b) => a.name.compareTo(b.name));

  List<KeyEntry> get keys =>
      _of<KeyEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  List<KnownHostEntry> get knownHosts => _of<KnownHostEntry>().toList();
  List<GroupEntry> get groups => _of<GroupEntry>().toList();

  List<ProxyEntry> get proxies =>
      _of<ProxyEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  List<PortForwardEntry> get forwards =>
      _of<PortForwardEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Past connections, newest first.
  List<ConnectionLogEntry> get history =>
      _of<ConnectionLogEntry>().toList()..sort((a, b) => b.startedAt.compareTo(a.startedAt));

  /// How many connections the history keeps; older ones are deleted.
  static const historyLimit = 200;

  /// Records a connection and keeps the history within [historyLimit].
  Future<void> logConnection(ConnectionLogEntry entry) async {
    await put(entry);
    final old = [for (final e in history.skip(historyLimit)) e.id];
    if (old.isNotEmpty) await putAll(const [], deleting: old);
  }

  /// The user's preferences; the defaults until something is chosen.
  PreferencesEntry get preferences => entry<PreferencesEntry>(PreferencesEntry.fixedId) ?? const PreferencesEntry();

  List<GroupEntry> groupChain(String path) {
    final parts = path.split('/').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    return [for (var i = parts.length; i > 0; i--) ?groupNamed(parts.take(i).join('/'))];
  }

  GroupEntry? groupNamed(String name) {
    final key = name.trim();
    if (key.isEmpty) return null;
    for (final g in _of<GroupEntry>()) {
      if (g.name.trim() == key) return g;
    }
    return null;
  }

  List<CloudLinkEntry> get cloudLinks =>
      _of<CloudLinkEntry>().toList()..sort((a, b) => a.provider.title.compareTo(b.provider.title));

  CloudRefreshEntry? lastCloudRefresh(String linkId) =>
      _of<CloudRefreshEntry>().where((refresh) => refresh.linkId == linkId).firstOrNull;

  bool isDeleted(String id) => _records[id]?.deleted ?? false;

  List<WorkspaceEntry> get workspaces =>
      _of<WorkspaceEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  List<FavoriteFolderEntry> favoriteFolders(String server) =>
      _of<FavoriteFolderEntry>().where((folder) => folder.server == server).toList()
        ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));

  List<SnippetEntry> get snippets =>
      _of<SnippetEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  List<SnippetFolderEntry> get snippetFolders => _of<SnippetFolderEntry>().toList();
  List<CommandHistoryEntry> get commandHistories => _of<CommandHistoryEntry>().toList();

  T? entry<T extends VaultEntry>(String? id) {
    final found = _entries[id];
    return found is T ? found : null;
  }

  /// Adds or replaces an entry as a change for the server.
  Future<void> put(VaultEntry entry) => putAll([entry]);

  Future<void> putAll(
    Iterable<VaultEntry> entries, {
    Iterable<String> deleting = const [],
    Iterable<VaultEntry> refreshed = const [],
  }) async {
    _requireUnlocked();
    for (final entry in entries) {
      _stage(entry, editedAt: _now);
    }
    for (final entry in refreshed) {
      _stage(entry, editedAt: _lastEditOf(entry.id));
    }
    deleting.forEach(_markDeleted);
    notifyListeners();
    await _save();
  }

  String get _now => _clock().toUtc().toIso8601String();

  static const _neverEdited = '1970-01-01T00:00:00.000Z';

  String _lastEditOf(String id) => switch (_records[id]) {
    null => _neverEdited,
    StoredRecord(deleted: true) => _now,
    final record => _decrypt(record)?['modified_at'] as String? ?? _neverEdited,
  };

  void _stage(VaultEntry entry, {required String editedAt}) {
    _records[entry.id] = _sealEntry(entry, _nextVersion(_records[entry.id]), editedAt: editedAt);
    _entries[entry.id] = entry;
  }

  StoredRecord _sealEntry(VaultEntry entry, int version, {String? editedAt}) {
    final plain = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'v': entry is UnknownEntry ? entry.schema : VaultEntry.currentSchema,
          'type': entry.type,
          'modified_at': editedAt ?? _now,
          'data': {..._newerFields(entry), ...entry.dataJson()},
        }),
      ),
    );
    final sealed = crypto.encryptRecord(_vaultKey!, _vaultId!, entry.id, version, plain);
    plain.fillRange(0, plain.length, 0);
    return StoredRecord(
      id: entry.id,
      version: version,
      sealed: sealed,
      dirty: true,
      synced: _records[entry.id]?.synced ?? false,
    );
  }

  Map<String, Object?> _newerFields(VaultEntry entry) {
    final stored = _records[entry.id], shown = _entries[entry.id];
    if (stored == null || shown == null || shown.type != entry.type) return const {};
    final data = _decrypt(stored)?['data'];
    if (data is! Map<String, dynamic>) return const {};
    final known = shown.dataJson().keys.toSet();
    return {
      for (final MapEntry(:key, :value) in data.entries)
        if (!known.contains(key)) key: value,
    };
  }

  /// Deletes an entry, keeping a tombstone for its record.
  Future<void> delete(String id) => putAll(const [], deleting: [id]);

  void _markDeleted(String id) {
    final current = _records[id];
    if (current == null || current.deleted) return;
    _records[id] = _tombstone(id, _nextVersion(current));
    _entries.remove(id);
  }

  /// A clean record's change is its next version; a dirty one's stays at
  /// the version the server has not accepted yet.
  static int _nextVersion(StoredRecord? current) =>
      current == null ? 1 : (current.dirty ? current.version : current.version + 1);

  // Sync state, used by lib/sync/.

  /// Not secret: the server holds the same values.
  String get vaultId => _vaultId!;

  /// Every record as stored, encrypted: for a backup.
  Iterable<StoredRecord> get storedRecords => _records.values;
  KdfParams get kdf => _kdf!;
  Sealed get wrapPw => _wrapPw!;

  /// The server revision this device has pulled up to.
  int get cursor => _cursor;

  /// This device's sync account; known only while unlocked.
  SyncAccount? get account => _account;

  bool get hasAccount => _sealedAccount != null;

  int get waitingChanges => _records.values.where((r) => r.dirty).length;

  void _setAccount(SyncAccount? account) {
    _account = account;
    _sealedAccount = account == null ? null : _sealLocal(account.toJson());
  }

  Sealed _sealLocal(Map<String, Object> json) {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(json)));
    final sealed = crypto.encryptLocal(_vaultKey!, _vaultId!, plain);
    plain.fillRange(0, plain.length, 0);
    return sealed;
  }

  static Map<String, Object> _placeOf(SyncAccount account) => {
    'server': account.server,
    'email': account.email.trim().toLowerCase(),
  };

  Map<String, Object?>? _lastAccount() {
    final account = _account, sealed = _sealedLastAccount;
    if (account != null) return _placeOf(account);
    if (sealed == null) return null;
    try {
      final plain = crypto.decryptLocal(_vaultKey!, _vaultId!, sealed);
      return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> setAccount(SyncAccount? account, {bool newAccount = false}) async {
    _requireUnlocked();
    final last = _lastAccount();
    final elsewhere = account != null && (newAccount || !mapEquals(last, _placeOf(account)));
    if (account == null && _account != null) _sealedLastAccount = _sealLocal(_placeOf(_account!));
    if (account != null) _sealedLastAccount = null;
    _setAccount(account);
    if (account == null || elsewhere) {
      _cursor = 0;
      if (elsewhere) serverBehind.clear();
      for (final MapEntry(key: id, value: record) in _records.entries.toList()) {
        _records[id] = record.copyWith(dirty: true, synced: elsewhere ? false : null);
      }
    }
    notifyListeners();
    await _save();
  }

  /// The keys of [password] when it is this vault's master password, for
  /// the account requests that prove it; null when it is not. The caller
  /// disposes them.
  Future<PasswordKeys?> passwordKeys(String password) async {
    _requireUnlocked();
    final keys = await crypto.deriveKeys(password, _kdf!);
    try {
      crypto.unwrapVaultKey(keys.keyEncryptionKey, _wrapPw!, _vaultId!).dispose();
    } on DecryptionFailed {
      keys.dispose();
      return null;
    }
    return keys;
  }

  /// `wrap_rk` for this vault under a recovery wrapping key.
  Sealed wrapForRecovery(SecureKey recoveryWrapKey) =>
      crypto.wrapVaultKeyForRecovery(recoveryWrapKey, _requireUnlocked(), _vaultId!);

  /// Every record changed here and not yet accepted by the server.
  List<StoredRecord> get dirtyRecords => [
    for (final r in _records.values)
      if (r.dirty) r,
  ];

  /// Applies one page of pulled records and moves the cursor past it.
  Future<void> applyPulled(Iterable<StoredRecord> remote, int cursor) async {
    _requireUnlocked();
    if (remote.isEmpty && cursor == _cursor) return;
    for (final r in remote) {
      _merge(r);
    }
    _cursor = cursor;
    notifyListeners();
    await _save();
  }

  /// Applies a push result. An accepted change stops being dirty only if
  /// the record was not edited again while it was on its way. A conflict
  /// is resolved against the server's current record.
  Future<void> applyPushed({
    required Iterable<StoredRecord> accepted,
    required Iterable<(String, StoredRecord?)> conflicts,
  }) async {
    _requireUnlocked();
    for (final sent in accepted) {
      final local = _records[sent.id];
      if (local == null) continue;
      _records[sent.id] = local.dirty && local.sameAs(sent)
          ? local.copyWith(dirty: false, synced: true)
          : local.copyWith(synced: true);
    }
    for (final (id, current) in conflicts) {
      final local = _records[id];
      if (local == null || !local.dirty) continue;
      final behind = current == null || current.version + 1 < local.version;
      if (behind && local.synced) {
        // The server lost what it accepted (a restore from a backup, or a
        // server serving old records on purpose). Taking its word would let
        // it bring back old versions: the change waits, and the user is told.
        serverBehind.add(id);
        continue;
      }
      if (current == null) {
        // The server has never had this record: it starts at version 1
        // there, whatever its local history, and is re-encrypted for it.
        if (local.version != 1) _records[id] = _reencrypt(local, 1);
      } else if (current.version + 1 < local.version) {
        // The server is behind this device (restored from a backup): the
        // local change becomes the server's next version.
        _records[id] = _reencrypt(local, current.version + 1);
      } else {
        _merge(current);
      }
    }
    notifyListeners();
    await _save();
  }

  /// Records the server says it lost, after it had accepted them: sync
  /// reports it, and nothing goes back until the user says so.
  final serverBehind = <String>{};

  /// The user confirmed that the server was restored from a backup: this
  /// device's records are offered to it again as new, from the versions it
  /// has now.
  Future<void> uploadAgain() async {
    _requireUnlocked();
    for (final id in serverBehind) {
      final local = _records[id];
      if (local != null) _records[id] = local.copyWith(synced: false);
    }
    serverBehind.clear();
    notifyListeners();
    await _save();
  }

  /// Brings one server record into the vault (docs/security-model.md,
  /// "Sync"). A version at or below what this device has is ignored, so a
  /// stored version never goes down. Against a local change, the newer edit
  /// wins by the `modified_at` time inside the two plaintexts, and an edit
  /// wins against a deletion, so no concurrent edit is lost. A server record
  /// that does not decrypt is reported as damaged and never replaces
  /// anything.
  void _merge(StoredRecord remote) {
    final local = _records[remote.id];
    if (local != null && !local.dirty && remote.version <= local.version) return;
    if (local != null && local.dirty && remote.version < local.version) return;

    Map<String, dynamic>? remoteDoc;
    if (!remote.deleted) {
      remoteDoc = _decrypt(remote);
      if (remoteDoc == null) {
        if (!damaged.contains(remote.id)) damaged.add(remote.id);
        return;
      }
    } else if (local != null && !local.deleted && !_proven(remote)) {
      // A deletion without a marker this vault's key opens may come from
      // the server alone: it never deletes what this device has. The entry
      // stays, and is reported.
      if (!damaged.contains(remote.id)) damaged.add(remote.id);
      return;
    }

    if (local != null && local.dirty && _localWins(local, remoteDoc)) {
      _records[remote.id] = _reencrypt(local, remote.version + 1);
      return;
    }

    _records[remote.id] = remote.copyWith(dirty: false, synced: true);
    damaged.remove(remote.id);
    if (remoteDoc == null) {
      _entries.remove(remote.id);
      return;
    }
    final entry = _entryOf(remote.id, remoteDoc);
    if (entry == null) {
      _entries.remove(remote.id);
      damaged.add(remote.id);
    } else {
      _entries[remote.id] = entry;
    }
  }

  bool _localWins(StoredRecord local, Map<String, dynamic>? remoteDoc) {
    if (remoteDoc == null) return !local.deleted;
    if (local.deleted) return false;
    final localDoc = _decrypt(local);
    if (localDoc == null) return false;
    final localTime = DateTime.tryParse(localDoc['modified_at'] as String? ?? '');
    final remoteTime = DateTime.tryParse(remoteDoc['modified_at'] as String? ?? '');
    if (localTime == null) return false;
    if (remoteTime == null) return true;
    return localTime.isAfter(remoteTime);
  }

  /// A dirty record moved to [version]: re-encrypted, since the version is
  /// bound into the ciphertext. Its content and `modified_at` are unchanged.
  StoredRecord _reencrypt(StoredRecord local, int version) {
    if (local.deleted || local.sealed == null) return _tombstone(local.id, version);
    final key = _requireUnlocked();
    final plain = crypto.decryptRecord(key, _vaultId!, local.id, local.version, local.sealed!);
    final sealed = crypto.encryptRecord(key, _vaultId!, local.id, version, plain);
    plain.fillRange(0, plain.length, 0);
    return StoredRecord(id: local.id, version: version, sealed: sealed, dirty: true, synced: local.synced);
  }

  /// The deletion of [id] at [version], with its marker: sealed under the
  /// vault key and bound to the record and version, so other devices can
  /// tell it came from a device of this vault, not from the server.
  StoredRecord _tombstone(String id, int version) {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(_deletionMarker)));
    final sealed = crypto.encryptRecord(_requireUnlocked(), _vaultId!, id, version, plain);
    return StoredRecord(
      id: id,
      version: version,
      deleted: true,
      sealed: sealed,
      dirty: true,
      synced: _records[id]?.synced ?? false,
    );
  }

  static const _deletionMarker = {'deleted': true};

  /// Whether a pulled deletion carries a marker this vault's key opens.
  bool _proven(StoredRecord tombstone) => _decrypt(tombstone)?['deleted'] == true;

  Map<String, dynamic>? _decrypt(StoredRecord record, [SecureKey? key]) {
    if (record.sealed == null) return null;
    try {
      final plain = crypto.decryptRecord(
        key ?? _requireUnlocked(),
        _vaultId!,
        record.id,
        record.version,
        record.sealed!,
      );
      final doc = jsonDecode(utf8.decode(plain));
      plain.fillRange(0, plain.length, 0);
      return doc is Map<String, dynamic> ? doc : null;
    } on DecryptionFailed {
      return null;
    } on FormatException {
      return null;
    }
  }

  static VaultEntry? _entryOf(String id, Map<String, dynamic>? doc) {
    final type = doc?['type'], data = doc?['data'], schema = doc?['v'];
    if (type is! String || data is! Map<String, dynamic>) return null;
    return VaultEntry.fromJson(id, type, data, schema: schema is int ? schema : VaultEntry.currentSchema);
  }

  SecureKey _requireUnlocked() {
    final key = _vaultKey;
    if (status != VaultStatus.unlocked || key == null) throw StateError('the vault is locked');
    return key;
  }

  /// Completes once every write started so far is on disk.
  Future<void> flush() => _writes.catchError((Object _) {});

  /// Writes are serialized, and each one replaces the file atomically.
  Future<void> _save() {
    final snapshot = jsonEncode({
      'format': formatVersion,
      'vault_id': _vaultId,
      'kdf': _kdf!.toJson(),
      'wrap_pw': _wrapPw!.toJson(),
      'cursor': _cursor,
      if (_sealedAccount != null) 'account': _sealedAccount!.toJson(),
      if (_sealedLastAccount != null) 'last_account': _sealedLastAccount!.toJson(),
      if (_wrapBio != null) 'biometric': {'wrap_bio': _wrapBio!.toJson(), 'protected_key': ?_protectedBio?.toJson()},
      'records': [for (final r in _records.values) r.toJson()],
    });
    // A failed write (a full disk, a permission problem) fails this save for
    // its caller, but must not poison the queue for every later write.
    final write = _writes.catchError((Object _) {}).then((_) async {
      final file = await _vaultFile;
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.$pid.tmp');
      await tmp.writeAsString(snapshot, flush: true);
      await tmp.rename(file.path);
    });
    _writes = write;
    return write;
  }

  static Future<void> _removeUnfinishedWrites(File file) async {
    final name = file.uri.pathSegments.last;
    try {
      await for (final other in file.parent.list()) {
        final otherName = other.uri.pathSegments.last;
        if (other is File && otherName.startsWith('$name.') && otherName.endsWith('.tmp')) await other.delete();
      }
    } on FileSystemException {
      return;
    }
  }

  @override
  void dispose() {
    lock();
    _lockFile.release();
    super.dispose();
  }
}
