import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart';

import '../teams/team_crypto.dart';
import 'entry_merge.dart';
import 'models.dart';
import 'take_back.dart';
import 'vault_crypto.dart';
import 'vault_lock_file.dart';

enum VaultStatus { loading, missing, locked, unlocked, unreadable }

enum VaultProblem { damaged, newerVersion, openElsewhere }

class UnreadableEntries implements Exception {
  const UnreadableEntries(this.count);

  final int count;
}

/// One record as stored: everything but the ciphertext is visible metadata.
class StoredRecord {
  const StoredRecord({
    required this.id,
    required this.version,
    this.deleted = false,
    this.sealed,
    this.dirty = false,
    this.synced = false,
    this.behind = false,
    this.unedited = false,
    this.maybeSent = false,
    this.sentEarlier = const {},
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

  final bool behind;

  final bool unedited;

  final bool maybeSent;

  final Set<String> sentEarlier;

  StoredRecord copyWith({bool? dirty, bool? synced, bool? behind, bool? unedited, bool? maybeSent}) => StoredRecord(
    id: id,
    version: version,
    deleted: deleted,
    sealed: sealed,
    dirty: dirty ?? this.dirty,
    synced: synced ?? this.synced,
    behind: behind ?? this.behind,
    unedited: unedited ?? this.unedited,
    maybeSent: maybeSent ?? this.maybeSent,
    sentEarlier: sentEarlier,
  );

  bool get holdsEdit => dirty && !unedited;

  StoredRecord offered({required bool holdsEdit}) =>
      copyWith(dirty: true, synced: false, behind: false, unedited: !holdsEdit);

  StoredRecord inPlaceOf(StoredRecord? current) => StoredRecord(
    id: id,
    version: version,
    deleted: deleted,
    sealed: sealed,
    dirty: true,
    synced: current?.synced ?? false,
    behind: current?.behind ?? false,
    sentEarlier: current == null || !current.dirty
        ? const {}
        : {...current.sentEarlier, if (current.maybeSent) ?current.nonce},
  );

  String? get nonce => sealed == null ? null : base64.encode(sealed!.nonce);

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
    if (behind) 'behind': true,
    if (dirty && unedited) 'unedited': true,
    if (dirty && sentEarlier.isNotEmpty) 'sent_earlier': [...sentEarlier],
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
    behind: j['behind'] as bool? ?? false,
    unedited: j['unedited'] as bool? ?? false,
    sentEarlier: {...?(j['sent_earlier'] as List?)?.cast<String>()},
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
    this.eraseAt,
  });

  /// The server's base address.
  final String server;
  final String email;
  final String deviceId;
  final String deviceName;

  /// The device token: the bearer for every request.
  final String token;

  final DateTime? eraseAt;

  SyncAccount withEmail(String email) => SyncAccount(
    server: server,
    email: email,
    deviceId: deviceId,
    deviceName: deviceName,
    token: token,
    eraseAt: eraseAt,
  );

  SyncAccount withEraseAt(DateTime? eraseAt) => SyncAccount(
    server: server,
    email: email,
    deviceId: deviceId,
    deviceName: deviceName,
    token: token,
    eraseAt: eraseAt,
  );

  bool isSameSignIn(SyncAccount? other) =>
      other != null && server == other.server && deviceId == other.deviceId && token == other.token;

  Map<String, Object> toJson() => {
    'server': server,
    'email': email,
    'device_id': deviceId,
    'device_name': deviceName,
    'token': token,
    if (eraseAt != null) 'erase_at': eraseAt!.toUtc().toIso8601String(),
  };

  static SyncAccount fromJson(Map<String, dynamic> j) => SyncAccount(
    server: j['server'] as String,
    email: j['email'] as String,
    deviceId: j['device_id'] as String,
    deviceName: j['device_name'] as String,
    token: j['token'] as String,
    eraseAt: DateTime.tryParse('${j['erase_at']}'),
  );
}

typedef _Staged = ({StoredRecord? before, VaultEntry? opened, StoredRecord record, VaultEntry? entry});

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
  bool _bioTakesScreenLock = false;

  SecureKey? _openVaultKey;
  MemberKeys? _memberKeys;

  SecureKey? get _vaultKey => _openVaultKey;
  set _vaultKey(SecureKey? key) {
    _memberKeys?.dispose();
    _memberKeys = null;
    _openVaultKey = key;
  }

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
        StoredRecord.fromJson(
          r as Map<String, dynamic>,
          dirtyByDefault: format == 1,
        ).copyWith(maybeSent: account != null || lastAccount != null),
    ];
    _vaultId = vaultId;
    _kdf = kdf;
    _wrapPw = wrapPw;
    _cursor = cursor;
    _sealedAccount = account;
    _sealedLastAccount = lastAccount;
    _wrapBio = wrapBio;
    _protectedBio = protectedBio;
    _bioTakesScreenLock = bio?['screen_lock'] == true;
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
    _unfinished.clear();
    damaged.clear();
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
    try {
      await _inTurn(() async {
        final file = await _vaultFile;
        if (await file.exists()) await file.delete();
      });
    } catch (_) {
      await load();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> Function()? beforeNewVault;
  Future<void> Function(Vault next, Map<String, String> movedIds)? beforeMoving;
  void Function({required bool brought})? afterMoving;

  Future<void> _saveNew() async {
    await beforeNewVault?.call();
    await _save();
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
      await _saveNew();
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
    try {
      await _saveNew();
    } catch (_) {
      _vaultKey = null;
      vaultKey.dispose();
      _forgetContents();
      rethrow;
    }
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
    _requireUnlocked();
    _finishEditing();
    late final EntryMerge merge;
    await _inTurn(() async {
      _requireUnlocked();
      final ownVaultId = _vaultId;
      final unreadable = damaged.where((id) => _records.containsKey(id) && !_entries.containsKey(id)).length;
      if (bringEntries && unreadable > 0) throw UnreadableEntries(unreadable);
      final next = Vault(crypto: _cryptoFuture, resolveFile: resolveFile, clock: _clock)
        .._crypto = _crypto
        .._vaultId = vaultId
        .._kdf = kdf
        .._wrapPw = wrapPw
        .._vaultKey = vaultKey
        .._cursor = cursor
        .._setAccount(account)
        .._records.addAll({for (final record in records) record.id: record.copyWith(dirty: false, synced: true)})
        .._openRecords(vaultKey);
      merge = mergeEntries(
        mine: bringEntries ? _entries.values.toList() : const [],
        theirs: next._entries.values,
        taken: next._records.keys.toSet(),
        newId: newId,
      );
      for (final entry in merge.add) {
        next._records[entry.id] = next._sealEntry(entry, 1);
        next._entries[entry.id] = entry;
      }
      if (bringEntries) await beforeMoving?.call(next, merge.movedIds);
      await next._write();
      if (_vaultId != ownVaultId) throw StateError('another vault');
      _becomes(next);
      afterMoving?.call(brought: bringEntries);
    });
    return (added: merge.add.length, already: merge.already);
  }

  void _becomes(Vault next) {
    _forgetContents();
    _vaultId = next._vaultId;
    _kdf = next._kdf;
    _wrapPw = next._wrapPw;
    _cursor = next._cursor;
    _sealedAccount = next._sealedAccount;
    _records.addAll(next._records);
    damaged.addAll(next.damaged);
    if (status == VaultStatus.unlocked) {
      _vaultKey!.dispose();
      _vaultKey = next._vaultKey;
      _account = next._account;
      _entries.addAll(next._entries);
    } else {
      next._vaultKey!.dispose();
    }
    notifyListeners();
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
    _signInTo(account);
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
    _takeWrap((kdf: kdf, wrapPw: wrapPw));
    notifyListeners();
    await _save();
  }

  void _takeWrap(({KdfParams kdf, Sealed wrapPw}) wrap) {
    _kdf = wrap.kdf;
    _wrapPw = wrap.wrapPw;
    _wrapBio = _protectedBio = null;
  }

  /// Whether this device can unlock the vault with biometrics.
  bool get biometricEnabled => _wrapBio != null;

  bool get biometricTakesScreenLock => biometricEnabled && _bioTakesScreenLock;

  /// On Android, `BK` as the Keystore encrypted it; null elsewhere.
  Sealed? get biometricProtectedKey => _protectedBio;

  Future<void> enableBiometric(SecureKey bk, {Sealed? protectedKey, bool screenLock = false}) async {
    final vaultKey = _requireUnlocked();
    await _saveBiometric(crypto.wrapVaultKeyForBiometric(bk, vaultKey, _vaultId!), protectedKey, screenLock);
  }

  /// Forgets biometric unlock on this device, locked or not.
  Future<void> disableBiometric() async {
    if (_wrapBio == null) return;
    await _saveBiometric(null, null, false);
  }

  Future<void> _saveBiometric(Sealed? wrap, Sealed? protectedKey, bool screenLock) async {
    final wrapBefore = _wrapBio, protectedBefore = _protectedBio, screenLockBefore = _bioTakesScreenLock;
    _wrapBio = wrap;
    _protectedBio = protectedKey;
    _bioTakesScreenLock = screenLock;
    try {
      await _save();
    } catch (_) {
      _wrapBio = wrapBefore;
      _protectedBio = protectedBefore;
      _bioTakesScreenLock = screenLockBefore;
      rethrow;
    } finally {
      notifyListeners();
    }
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

  Iterable<HostEntry> hostsAt(String address) {
    final wanted = address.trim().toLowerCase();
    return _of<HostEntry>().where((host) => host.host.trim().toLowerCase() == wanted);
  }

  List<IdentityEntry> get identities => _of<IdentityEntry>().toList()..sort((a, b) => a.name.compareTo(b.name));

  List<KeyEntry> get keys =>
      _of<KeyEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  List<KnownHostEntry> get knownHosts => _of<KnownHostEntry>().toList();
  List<GroupEntry> get groups => _of<GroupEntry>().toList();

  List<ProxyEntry> get proxies =>
      _of<ProxyEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  List<RelayEntry> get relays =>
      _of<RelayEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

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

  bool isDeletedForSure(String id) => switch (_records[id]) {
    final record? => record.deleted && _proven(record),
    null => false,
  };

  List<WorkspaceEntry> get workspaces =>
      _of<WorkspaceEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  List<FavoriteFolderEntry> favoriteFolders(String server) =>
      _of<FavoriteFolderEntry>().where((folder) => folder.server == server).toList()
        ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));

  List<SnippetEntry> get snippets =>
      _of<SnippetEntry>().toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  List<SnippetFolderEntry> get snippetFolders => _of<SnippetFolderEntry>().toList();
  List<CommandHistoryEntry> get commandHistories => _of<CommandHistoryEntry>().toList();

  List<SessionLogEntry> get sessionLogs =>
      _of<SessionLogEntry>().toList()
        ..sort((a, b) => a.endedAt == b.endedAt ? a.id.compareTo(b.id) : b.endedAt.compareTo(a.endedAt));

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
      _show(_staged(entry, editedAt: _now));
    }
    for (final entry in refreshed) {
      _show(_staged(entry, editedAt: _lastEditOf(entry.id)));
    }
    deleting.forEach(_markDeleted);
    notifyListeners();
    await _save();
  }

  Future<int> addAllOrNone(Iterable<VaultEntry> entries) async {
    _requireUnlocked();
    _Staged stage(VaultEntry entry) => _staged(entry, editedAt: _lastEditOf(entry.id));
    bool isHere(_Staged one) => _records[one.record.id]?.deleted == false;
    final added = await _showOnceWritten([
      for (final entry in entries)
        if (!_entries.containsKey(entry.id)) stage(entry),
    ], again: (one) => isHere(one) ? null : stage(one.entry!));
    return added.length;
  }

  Future<void> putAllOrNone(
    Iterable<VaultEntry> entries, {
    Iterable<String> deleting = const [],
    Future<void> Function()? togetherWith,
  }) async {
    _requireUnlocked();
    await _showOnceWritten(
      [for (final entry in entries) _staged(entry, editedAt: _now), for (final id in deleting) ?_stagedDeletion(id)],
      again: _onWhatIsHere,
      togetherWith: togetherWith,
    );
  }

  _Staged? _onWhatIsHere(_Staged one) {
    _requireUnlocked();
    final entry = one.entry, id = one.record.id;
    if (entry == null) return _stagedDeletion(id);
    if (one.opened != null && !_entries.containsKey(id)) return null;
    return _staged(onLatest(this, entry, opened: one.opened), editedAt: _now);
  }

  Future<List<_Staged>> _showOnceWritten(
    List<_Staged> staged, {
    required _Staged? Function(_Staged one) again,
    Future<void> Function()? togetherWith,
  }) async {
    final vaultId = _vaultId;
    bool isCurrent(_Staged one) => identical(_records[one.record.id], one.before);
    await _inTurn(() async {
      var other = togetherWith;
      do {
        if (_vaultId != vaultId) throw StateError('another vault');
        staged = [for (final one in staged) ?(isCurrent(one) ? one : again(one))];
        await _write(adding: staged.map((one) => one.record));
        try {
          await other?.call();
          other = null;
        } catch (_) {
          await _write().then((_) {}, onError: (_) {});
          rethrow;
        }
      } while (_vaultId != vaultId || !staged.every(isCurrent));
      staged.forEach(_show);
      notifyListeners();
    });
    return staged;
  }

  final _unfinished = <String, ({StoredRecord draft, StoredRecord? changes})>{};

  void keepUnfinished(VaultEntry draft) =>
      _unfinished[draft.id] = (draft: _sealEntry(draft, 1), changes: _records[draft.id]);

  void forgetUnfinished(String id) => _unfinished.remove(id);

  Iterable<({E draft, E? changes})> unfinished<E extends VaultEntry>() => [
    if (status == VaultStatus.unlocked)
      for (final kept in _unfinished.values)
        if ((_opened(kept.draft), _opened(kept.changes)) case (
          final E draft,
          final before,
        ) when before == null || _entries.containsKey(draft.id))
          (draft: draft, changes: before is E ? before : null),
  ];

  VaultEntry? _opened(StoredRecord? record) =>
      record == null || record.deleted ? null : _entryOf(record.id, _decrypt(record));

  String get _now => _clock().toUtc().toIso8601String();

  static const _neverEdited = '1970-01-01T00:00:00.000Z';

  String _lastEditOf(String id) => switch (_records[id]) {
    null => _neverEdited,
    StoredRecord(deleted: true) => _now,
    final record => _decrypt(record)?['modified_at'] as String? ?? _neverEdited,
  };

  _Staged _staged(VaultEntry entry, {required String editedAt}) {
    _requireUnlocked();
    final whole = _withStoredNewerFields(entry);
    final before = _records[entry.id];
    return (
      before: before,
      opened: _entries[entry.id],
      record: _sealEntry(whole, _nextVersion(before), editedAt: editedAt),
      entry: whole,
    );
  }

  _Staged? _stagedDeletion(String id) {
    final current = _records[id];
    if (current == null || current.deleted) return null;
    final tombstone = _tombstone(id, _nextVersion(current)).inPlaceOf(current);
    return (before: current, opened: _entries[id], record: tombstone, entry: null);
  }

  void _show(_Staged staged) {
    final id = staged.record.id, entry = staged.entry;
    _records[id] = staged.record;
    if (entry == null) {
      _entries.remove(id);
    } else if (status == VaultStatus.unlocked) {
      _entries[id] = entry;
    }
  }

  StoredRecord _sealEntry(VaultEntry entry, int version, {String? editedAt}) {
    final plain = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'v': entry is UnknownEntry ? entry.schema : VaultEntry.currentSchema,
          'type': entry.type,
          'modified_at': editedAt ?? _now,
          'data': {...entry.newerFields, ...entry.dataJson()},
        }),
      ),
    );
    final sealed = crypto.encryptRecord(_vaultKey!, _vaultId!, entry.id, version, plain);
    plain.fillRange(0, plain.length, 0);
    return StoredRecord(id: entry.id, version: version, sealed: sealed).inPlaceOf(_records[entry.id]);
  }

  VaultEntry _withStoredNewerFields(VaultEntry entry) {
    final stored = _entries[entry.id];
    if (entry is UnknownEntry || stored?.type != entry.type || stored!.newerFields.isEmpty) return entry;
    return VaultEntry.fromJson(entry.id, entry.type, {
      ...entry.newerFields,
      ...stored.newerFields,
      ...entry.dataJson(),
    });
  }

  /// Deletes an entry, keeping a tombstone for its record.
  Future<void> delete(String id) => putAll(const [], deleting: [id]);

  void _markDeleted(String id) {
    if (_stagedDeletion(id) case final deletion?) _show(deletion);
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

  Future<void> setAccount(
    SyncAccount? account, {
    bool newAccount = false,
    ({KdfParams kdf, Sealed wrapPw})? newWrap,
  }) async {
    _requireUnlocked();
    if (newWrap != null) _takeWrap(newWrap);
    if (account == null) {
      if (_account != null) _sealedLastAccount = _sealLocal(_placeOf(_account!));
      _setAccount(null);
    } else {
      _signInTo(account, newAccount: newAccount);
    }
    notifyListeners();
    await _save();
  }

  Future<void> updateAccount(SyncAccount account) async {
    _requireUnlocked();
    if (!account.isSameSignIn(_account)) throw StateError('another sign-in');
    _setAccount(account);
    notifyListeners();
    await _save();
  }

  void _signInTo(SyncAccount account, {bool newAccount = false}) {
    final elsewhere = newAccount || !mapEquals(_lastAccount(), _placeOf(account));
    _sealedLastAccount = null;
    _setAccount(account);
    _cursor = 0;
    if (elsewhere) _records.updateAll((_, record) => _startedOver(record));
  }

  StoredRecord _startedOver(StoredRecord record) {
    if (!_opens(record)) return record.copyWith(dirty: false, synced: false, behind: false);
    final first = record.version == 1 ? record : _reencrypt(record, 1);
    return first.offered(holdsEdit: record.holdsEdit);
  }

  bool _opens(StoredRecord record) => record.deleted || _decrypt(record) != null;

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

  MemberKeys get memberKeys => _memberKeys ??= TeamCrypto(crypto.sodium).memberKeys(_heldKey);

  Sealed sealLogsKey(SecureKey logsKey) => crypto.wrapLogsKey(_heldKey, logsKey, _vaultId!);

  SecureKey openLogsKey(Sealed wrapped) => crypto.unwrapLogsKey(_heldKey, wrapped, _vaultId!);

  SecureKey get _heldKey => _vaultKey ?? (throw StateError('the vault is locked'));

  /// Every record changed here and not yet accepted by the server.
  List<StoredRecord> get dirtyRecords => [
    for (final r in _records.values)
      if (r.dirty) r,
  ];

  List<StoredRecord> sending(List<StoredRecord> records) => [
    for (final record in records)
      if (_records[record.id] case final current? when current.sameAs(record))
        _records[record.id] = current.copyWith(maybeSent: true),
  ];

  void pullFromStart() => _cursor = 0;

  Future<void> applyPulled(Iterable<StoredRecord> remote, int cursor, {bool everything = false}) async {
    _requireUnlocked();
    final lost = everything ? _missingFrom({for (final r in remote) r.id}) : const <StoredRecord>[];
    if (remote.isEmpty && lost.isEmpty && cursor == _cursor) return;
    for (final r in remote) {
      _merge(r);
    }
    for (final r in lost) {
      _records[r.id] = r.copyWith(behind: true);
    }
    _cursor = cursor;
    notifyListeners();
    await _save();
  }

  List<StoredRecord> _missingFrom(Set<String> ids) => [
    for (final r in _records.values)
      if (r.synced && !r.behind && !r.deleted && !ids.contains(r.id) && _opens(r)) r,
  ];

  Future<void> applyPushed({
    required Iterable<StoredRecord> accepted,
    required Iterable<(String, StoredRecord?)> conflicts,
  }) async {
    _requireUnlocked();
    for (final sent in accepted) {
      final local = _records[sent.id];
      if (local == null) continue;
      _records[sent.id] = local.dirty && !local.sameAs(sent)
          ? _changedSince(sent, local)
          : local.copyWith(dirty: false, synced: true, behind: false);
    }
    for (final (id, current) in conflicts) {
      final local = _records[id];
      if (local == null || !local.dirty) continue;
      final behind = current == null || current.version + 1 < local.version;
      if (behind && local.synced) {
        _records[id] = local.copyWith(behind: true);
        continue;
      }
      if (current == null) {
        if (local.version != 1) _records[id] = _startedOver(local);
      } else {
        _merge(current);
      }
    }
    notifyListeners();
    await _save();
  }

  Set<String> get serverBehind => {
    for (final r in _records.values)
      if (r.behind) r.id,
  };

  Future<void> uploadAgain() async {
    _requireUnlocked();
    for (final id in serverBehind) {
      final record = _records[id]!;
      _records[id] = record.offered(holdsEdit: record.holdsEdit);
    }
    _cursor = 0;
    notifyListeners();
    await _save();
  }

  StoredRecord _changedSince(StoredRecord accepted, StoredRecord local) =>
      _reencrypt(local, accepted.version + 1).copyWith(synced: true);

  bool _sentFromHere(StoredRecord remote, StoredRecord local) =>
      local.dirty && local.sentEarlier.contains(remote.nonce) && _decrypt(remote) != null;

  void _merge(StoredRecord remote) {
    final local = _records[remote.id];
    if (local != null && local.sameAs(remote)) {
      _records[remote.id] = local.copyWith(dirty: false, synced: true, behind: false);
      return;
    }
    if (local != null && _sentFromHere(remote, local)) {
      _records[remote.id] = _changedSince(remote, local);
      return;
    }
    if (local != null && local.synced && _staysOver(local, remote)) {
      if (_wentBack(local, remote)) _records[remote.id] = local.copyWith(behind: true);
      return;
    }

    final remoteDoc = remote.deleted ? null : _decrypt(remote);
    final offeredAgain = local != null && local.dirty && !local.synced && remote.version < local.version;
    if (offeredAgain && (local.deleted ? !remote.deleted : remoteDoc == null && _opens(local))) {
      _records[remote.id] = _reencrypt(local, remote.version + 1);
      return;
    }
    if (!remote.deleted) {
      if (remoteDoc == null) {
        if (!damaged.contains(remote.id)) damaged.add(remote.id);
        return;
      }
    } else if (local != null && !local.deleted && !_proven(remote)) {
      if (!damaged.contains(remote.id)) damaged.add(remote.id);
      return;
    }

    if (local != null && local.dirty && _localWins(local, remote, remoteDoc)) {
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

  bool _staysOver(StoredRecord local, StoredRecord remote) =>
      remote.version < local.version || (!local.dirty && remote.version == local.version && _opens(local));

  bool _wentBack(StoredRecord local, StoredRecord remote) {
    if (local.deleted && remote.deleted) return false;
    if (!local.dirty || remote.version + 1 < local.version) return true;
    return !local.deleted && !remote.deleted && _editedAfter(_decrypt(remote), _decrypt(local));
  }

  bool _localWins(StoredRecord local, StoredRecord remote, Map<String, dynamic>? remoteDoc) {
    if (local.deleted) return false;
    if (remote.deleted) return !(local.unedited && _isLater(remote, local));
    return _editedAfter(_decrypt(local), remoteDoc);
  }

  static bool _isLater(StoredRecord deletion, StoredRecord uneditedCopy) =>
      uneditedCopy.version == 1 || deletion.version > uneditedCopy.version;

  static bool _editedAfter(Map<String, dynamic>? doc, Map<String, dynamic>? other) {
    final (log, otherLog) = (_sessionLogIn(doc), _sessionLogIn(other));
    final differentLogs = log != null && otherLog != null && log['log_id'] != otherLog['log_id'];
    final (at, otherAt) = differentLogs
        ? (log['ended_at'], otherLog['ended_at'])
        : (doc?['modified_at'], other?['modified_at']);
    final time = DateTime.tryParse('$at'), otherTime = DateTime.tryParse('$otherAt');
    return time != null && (otherTime == null || time.isAfter(otherTime));
  }

  static Map<String, dynamic>? _sessionLogIn(Map<String, dynamic>? doc) => switch (doc) {
    {'type': SessionLogEntry.recordType, 'data': final Map<String, dynamic> data} => data,
    _ => null,
  };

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

  Future<void> _inTurn(Future<void> Function() operation) =>
      _writes = _writes.catchError((Object _) {}).then((_) => operation());

  Future<void> _save() => _inTurn(() async {
    if (_vaultId != null) await _write();
  });

  static const _writtenAtOnce = 64 * 1024;

  Future<void> _write({Iterable<StoredRecord> adding = const []}) async {
    final records = {..._records, for (final r in adding) r.id: r}.values.toList();
    final beforeRecords = jsonEncode({
      'format': formatVersion,
      'vault_id': _vaultId,
      'kdf': _kdf!.toJson(),
      'wrap_pw': _wrapPw!.toJson(),
      'cursor': _cursor,
      if (_sealedAccount != null) 'account': _sealedAccount!.toJson(),
      if (_sealedLastAccount != null) 'last_account': _sealedLastAccount!.toJson(),
      if (_wrapBio != null)
        'biometric': {
          'wrap_bio': _wrapBio!.toJson(),
          'protected_key': ?_protectedBio?.toJson(),
          if (_bioTakesScreenLock) 'screen_lock': true,
        },
    });
    final file = await _vaultFile;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.$pid.tmp');
    final out = await tmp.open(mode: FileMode.write);
    try {
      final text = StringBuffer(beforeRecords.substring(0, beforeRecords.length - 1))..write(',"records":[');
      for (final (i, record) in records.indexed) {
        if (i > 0) text.write(',');
        text.write(jsonEncode(record.toJson()));
        if (text.length < _writtenAtOnce) continue;
        await out.writeString('$text');
        text.clear();
      }
      text.write(']}');
      await out.writeString('$text');
      await out.flush();
    } finally {
      await out.close();
    }
    await tmp.rename(file.path);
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
