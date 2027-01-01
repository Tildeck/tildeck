import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart';

import '../ssh/known_hosts.dart' show KnownHost;
import '../teams/team_crypto.dart';
import '../teams/team_event.dart' show TeamRole;
import 'entry_merge.dart';
import 'models.dart';
import 'take_back.dart';
import 'vault_crypto.dart';
import 'vault_lock_file.dart';

part 'personal_vault.dart';
part 'shared_vault.dart';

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
    this.author,
    this.signature,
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

  final String? author;

  final Uint8List? signature;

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
    author: author,
    signature: signature,
  );

  StoredRecord withoutSignature() => StoredRecord(
    id: id,
    version: version,
    deleted: deleted,
    sealed: sealed,
    dirty: dirty,
    synced: synced,
    behind: behind,
    unedited: unedited,
    maybeSent: maybeSent,
    sentEarlier: sentEarlier,
    author: author,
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
    author: author,
    signature: signature,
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
    'author': ?author,
    if (signature != null) 'signature': base64.encode(signature!),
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
    author: j['author'] as String?,
    signature: j['signature'] == null ? null : base64.decode(j['signature'] as String),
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

typedef HostPlace = ({Vault vault, HostEntry host});

typedef _Staged = ({Object? key, StoredRecord? before, VaultEntry? opened, StoredRecord record, VaultEntry? entry});

abstract class Vault extends ChangeNotifier {
  Vault._({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  VaultCrypto get crypto;

  VaultStatus get status;

  StoredRecord _seal(String id, int version, Uint8List plain, {bool deleted = false});

  Uint8List _open(StoredRecord record);

  Future<void> _write({Iterable<StoredRecord> adding});

  bool get takesChanges => true;

  Object? get _keyInUse => null;

  VaultEntry _admitted(VaultEntry entry) => entry;

  void _keepOver(StoredRecord local, StoredRecord? remote) => _records[local.id] = local.copyWith(behind: true);

  String? _vaultId;
  final _records = <String, StoredRecord>{};
  int _cursor = 0;
  final _entries = <String, VaultEntry>{};

  /// Records that failed to decrypt at unlock or when pulled: changed on
  /// disk, damaged, or not from this vault. They are kept untouched and
  /// reported, never silently dropped.
  final damaged = <String>[];

  Future<void> _writes = Future.value();

  @mustCallSuper
  void _forgetContents() {
    _vaultId = null;
    _cursor = 0;
    _records.clear();
    _entries.clear();
    _unfinished.clear();
    damaged.clear();
  }

  void _openRecords() {
    _entries.clear();
    damaged.clear();
    for (final record in _records.values) {
      if (record.deleted || record.sealed == null) continue;
      final entry = _entryIn(record.id, _decrypt(record));
      if (entry == null) {
        damaged.add(record.id);
      } else {
        _entries[record.id] = entry;
      }
    }
  }

  final beforeClosing = <VoidCallback>{};

  void _finishEditing() {
    for (final finish in beforeClosing.toList()) {
      finish();
    }
  }

  String newId() => VaultCrypto.newId();

  Iterable<VaultEntry> get everything => _entries.values;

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

  List<DatabaseEntry> databasesOn(String hostId) =>
      _of<DatabaseEntry>().where((database) => database.hostId == hostId).toList()
        ..sort((a, b) => a.database.toLowerCase().compareTo(b.database.toLowerCase()));

  List<DatabaseEntry> get databasesOfDeletedHosts =>
      _of<DatabaseEntry>().where((database) => isDeletedForSure(database.hostId)).toList();

  /// Past connections, newest first.
  List<ConnectionLogEntry> get history =>
      _of<ConnectionLogEntry>().toList()..sort((a, b) => b.startedAt.compareTo(a.startedAt));

  PersonalVault get personal;

  String? get sharedId => null;

  HostPlace at(HostEntry host) => (vault: this, host: host);

  String refTo(String hostId) => sharedId == null ? hostId : '$sharedId/$hostId';

  PreferencesEntry get preferences =>
      personal.entry<PreferencesEntry>(PreferencesEntry.fixedId) ?? const PreferencesEntry();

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
      _show(_staged(entry, editedAt: _editTimeOf(entry.id)));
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
    Iterable<String> startingDeleted = const [],
    Future<void> Function()? togetherWith,
  }) async {
    _requireUnlocked();
    await _showOnceWritten(
      [
        for (final id in startingDeleted) _stagedAsDeleted(id),
        for (final entry in entries) _staged(entry, editedAt: _editTimeOf(entry.id)),
        for (final id in deleting) ?_stagedDeletion(id),
      ],
      again: _onWhatIsHere,
      togetherWith: togetherWith,
    );
  }

  _Staged? _onWhatIsHere(_Staged one) {
    _requireUnlocked();
    final entry = one.entry, id = one.record.id;
    if (entry == null) return one.before == null ? _stagedAsDeleted(id) : _stagedDeletion(id);
    if (one.opened != null && !_entries.containsKey(id)) return null;
    return _staged(onLatest(this, entry, opened: one.opened), editedAt: _editTimeOf(id));
  }

  Future<List<_Staged>> _showOnceWritten(
    List<_Staged> staged, {
    required _Staged? Function(_Staged one) again,
    Future<void> Function()? togetherWith,
  }) async {
    final vaultId = _vaultId;
    bool isCurrent(_Staged one) => identical(one.key, _keyInUse) && identical(_records[one.record.id], one.before);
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
      record == null || record.deleted ? null : _entryIn(record.id, _decrypt(record));

  String get _now => _clock().toUtc().toIso8601String();

  String _editTimeOf(String id) => _now;

  static const _neverEdited = '1970-01-01T00:00:00.000Z';

  String _lastEditOf(String id) => switch (_records[id]) {
    null => _neverEdited,
    StoredRecord(deleted: true) => _now,
    final record => _decrypt(record)?['modified_at'] as String? ?? _neverEdited,
  };

  _Staged _staged(VaultEntry entry, {required String editedAt}) {
    _requireTakesChanges();
    final whole = _withStoredNewerFields(entry);
    final before = _records[entry.id];
    return (
      key: _keyInUse,
      before: before,
      opened: _entries[entry.id],
      record: _sealEntry(whole, _nextVersion(before), editedAt: editedAt),
      entry: whole,
    );
  }

  _Staged? _stagedDeletion(String id) {
    _requireTakesChanges();
    final current = _records[id];
    if (current == null || current.deleted) return null;
    final tombstone = _tombstone(id, _nextVersion(current)).inPlaceOf(current);
    return (key: _keyInUse, before: current, opened: _entries[id], record: tombstone, entry: null);
  }

  _Staged _stagedAsDeleted(String id) {
    _requireTakesChanges();
    return (key: _keyInUse, before: null, opened: null, record: _tombstone(id, 1).inPlaceOf(null), entry: null);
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
    final record = _seal(entry.id, version, plain);
    plain.fillRange(0, plain.length, 0);
    return record.inPlaceOf(_records[entry.id]);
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

  @visibleForTesting
  Iterable<StoredRecord> get storedRecords => _records.values;
  int get cursor => _cursor;

  bool isWaiting(String id) => _records[id]?.dirty ?? false;

  int get waitingChanges => _records.values.where((r) => r.dirty).length;

  StoredRecord _startedOver(StoredRecord record) {
    if (!_opens(record)) return _notOffered(record);
    final first = record.version == 1 ? record : _reencrypt(record, 1);
    return first.offered(holdsEdit: record.holdsEdit);
  }

  static StoredRecord _notOffered(StoredRecord record) => record.copyWith(dirty: false, synced: false, behind: false);

  bool _opens(StoredRecord record) => record.deleted ? _proven(record) : _decrypt(record) != null;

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
      _keepOver(r, null);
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
        _keepOver(local, current);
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

  bool isSettled(VaultEntry entry) => entry.newerFields.isEmpty && !serverBehind.contains(entry.id);

  Set<String> get serverBehind => {
    for (final r in _records.values)
      if (r.behind) r.id,
  };

  Future<void> uploadAgain() async {
    _requireUnlocked();
    for (final id in serverBehind) {
      final record = _records[id]!;
      _records[id] = _opens(record) ? record.offered(holdsEdit: record.holdsEdit) : _notOffered(record);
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
      if (_wentBack(local, remote)) _keepOver(local, remote);
      return;
    }

    final remoteDoc = remote.deleted ? null : _decrypt(remote);
    final offeredAgain = local != null && local.dirty && !local.synced && remote.version < local.version;
    if (offeredAgain && (local.deleted ? !remote.deleted : remoteDoc == null) && _opens(local)) {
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
    final entry = _entryIn(remote.id, remoteDoc);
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
    final plain = _open(local);
    final record = _seal(local.id, version, plain);
    plain.fillRange(0, plain.length, 0);
    return record.copyWith(dirty: true, synced: local.synced);
  }

  /// The deletion of [id] at [version], with its marker: sealed under the
  /// vault key and bound to the record and version, so other devices can
  /// tell it came from a device of this vault, not from the server.
  StoredRecord _tombstone(String id, int version) {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(_deletionMarker)));
    return _seal(id, version, plain, deleted: true).copyWith(dirty: true, synced: _records[id]?.synced ?? false);
  }

  static const _deletionMarker = {'deleted': true};

  /// Whether a pulled deletion carries a marker this vault's key opens.
  bool _proven(StoredRecord tombstone) => _decrypt(tombstone)?['deleted'] == true;

  Map<String, dynamic>? _decrypt(StoredRecord record) {
    if (record.sealed == null) return null;
    try {
      final plain = _open(record);
      final doc = jsonDecode(utf8.decode(plain));
      plain.fillRange(0, plain.length, 0);
      return doc is Map<String, dynamic> ? doc : null;
    } on DecryptionFailed {
      return null;
    } on FormatException {
      return null;
    }
  }

  VaultEntry? _entryIn(String id, Map<String, dynamic>? doc) {
    final type = doc?['type'], data = doc?['data'], schema = doc?['v'];
    if (type is! String || data is! Map<String, dynamic>) return null;
    return _admitted(VaultEntry.fromJson(id, type, data, schema: schema is int ? schema : VaultEntry.currentSchema));
  }

  void _requireTakesChanges() {
    _requireUnlocked();
    if (!takesChanges) throw StateError('the vault takes no changes');
  }

  void _requireUnlocked() {
    if (status != VaultStatus.unlocked) throw StateError('the vault is locked');
  }

  /// Completes once every write started so far is on disk.
  Future<void> flush() => _writes.catchError((Object _) {});

  Future<void> _inTurn(Future<void> Function() operation) =>
      _writes = _writes.catchError((Object _) {}).then((_) => operation());

  Future<void> _save() => _inTurn(() async {
    if (_vaultId != null) await _write();
  });

  static const _writtenAtOnce = 64 * 1024;

  Future<void> _writeFile(File file, Map<String, Object?> content, {required Iterable<StoredRecord> adding}) async {
    final records = {..._records, for (final r in adding) r.id: r}.values.toList();
    final beforeRecords = jsonEncode(content);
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
}
