part of 'vault.dart';

class SharedVault extends Vault {
  SharedVault._({
    required this.file,
    required this.personal,
    required this.vaultId,
    required this.team,
    required this.account,
    required this._generation,
    required this._sealedKey,
    super.clock,
  }) : super._() {
    _vaultId = vaultId;
  }

  static const _formatVersion = 1;

  static SharedVault create({
    required File file,
    required PersonalVault personal,
    required SharedVaultPlace place,
    required String account,
    required Uint8List sealedKey,
    DateTime Function()? clock,
  }) => SharedVault._(
    file: file,
    personal: personal,
    vaultId: place.vault,
    team: place.team,
    account: account,
    generation: place.generation,
    sealedKey: sealedKey,
    clock: clock,
  );

  static Future<SharedVault> load(File file, PersonalVault personal, {DateTime Function()? clock}) async {
    final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    if (j['format'] != _formatVersion) throw const FormatException('not a shared vault file');
    List<StoredRecord> records(String name) => [
      for (final record in (j[name] as List).cast<Map<String, dynamic>>()) StoredRecord.fromJson(record),
    ];
    final vault =
        SharedVault._(
            file: file,
            personal: personal,
            vaultId: j['vault'] as String,
            team: j['team'] as String,
            account: j['account'] as String,
            generation: j['generation'] as int,
            sealedKey: base64.decode(j['sealed_key'] as String),
            clock: clock,
          )
          .._cursor = j['cursor'] as int
          .._droppedChanges = j['dropped_changes'] as int;
    for (final record in records('records')) {
      vault._records[record.id] = record.copyWith(maybeSent: true);
    }
    for (final copy in records('server_copies')) {
      vault._serverCopies[copy.id] = copy;
    }
    vault.refused.addAll((j['refused'] as List).cast());
    return vault;
  }

  final File file;

  @override
  final PersonalVault personal;

  @override
  final String vaultId;

  @override
  String get sharedId => vaultId;

  final String team;
  final String account;

  int _generation;
  Uint8List _sealedKey;
  SecureKey? _openKey;

  int get generation => _generation;

  SharedVaultPlace get place => (team: team, vault: vaultId, generation: _generation);

  TeamRole _role = TeamRole.reader;
  TeamRole get role => _role;
  set role(TeamRole role) {
    if (role == _role) return;
    _role = role;
    notifyListeners();
  }

  @override
  bool get takesChanges => _role != TeamRole.reader;

  List<String> _foldedGroups = const [];
  List<String> get foldedGroups => _foldedGroups;
  set foldedGroups(List<String> groups) {
    _foldedGroups = groups;
    notifyListeners();
  }

  String get name => entry<SharedVaultNameEntry>(SharedVaultNameEntry.fixedId)?.name ?? '';

  @override
  VaultCrypto get crypto => personal.crypto;

  TeamCrypto get _teamCrypto => TeamCrypto(crypto.sodium);

  @override
  VaultStatus get status => _openKey == null ? VaultStatus.locked : VaultStatus.unlocked;

  SecureKey get _heldKey => _openKey ?? (throw StateError('the vault is locked'));

  @override
  Object get _keyInUse => _sealedKey;

  bool open({required String check}) {
    if (status == VaultStatus.unlocked) return true;
    final key = _teamCrypto.openSharedKey(personal.memberKeys, _sealedKey, check: check, team: team, vault: vaultId);
    if (key == null) return false;
    _openKey = key;
    _openRecords();
    notifyListeners();
    return true;
  }

  void lock() {
    if (status == VaultStatus.locked) return;
    _finishEditing();
    _openKey!.dispose();
    _openKey = null;
    _entries.clear();
    notifyListeners();
  }

  bool _isDeletedFromDevice = false;
  bool get isDeletedFromDevice => _isDeletedFromDevice;

  Future<void> deleteFromDevice() async {
    _isDeletedFromDevice = true;
    lock();
    _forgetContents();
    notifyListeners();
    await _inTurn(() async {
      if (await file.exists()) await file.delete();
    });
  }

  @override
  void _forgetContents() {
    super._forgetContents();
    _serverCopies.clear();
    refused.clear();
  }

  @override
  StoredRecord _seal(String id, int version, Uint8List plain, {bool deleted = false}) =>
      _sealUnder(_heldKey, place, id, version, plain, deleted: deleted);

  StoredRecord _sealUnder(
    SecureKey key,
    SharedVaultPlace place,
    String id,
    int version,
    Uint8List plain, {
    required bool deleted,
  }) {
    final sealed = crypto.encryptSharedRecord(key, place, id, version, plain);
    final head = (id: id, version: version, deleted: deleted, author: account);
    return StoredRecord(
      id: id,
      version: version,
      deleted: deleted,
      sealed: sealed,
      author: account,
      signature: _teamCrypto.signRecord(personal.memberKeys, place, head, sealed),
    );
  }

  @override
  Uint8List _open(StoredRecord record) =>
      crypto.decryptSharedRecord(_heldKey, place, record.id, record.version, record.sealed!);

  bool holds(StoredRecord record, PublicMemberKeys authorKeys) =>
      signatureHolds(_teamCrypto, place, record, authorKeys);

  static bool signatureHolds(
    TeamCrypto crypto,
    SharedVaultPlace place,
    StoredRecord record,
    PublicMemberKeys authorKeys,
  ) => switch (record) {
    StoredRecord(:final sealed?, :final author?, :final signature?) => crypto.recordSignatureHolds(
      authorKeys,
      place,
      (id: record.id, version: record.version, deleted: record.deleted, author: author),
      sealed,
      signature,
    ),
    _ => false,
  };

  Uint8List sealKeyTo(PublicMemberKeys member) => _teamCrypto.sealSharedKey(_heldKey, member);

  bool reads(StoredRecord record) => _opens(record);

  bool accepts(StoredRecord record, PublicMemberKeys? authorKeys) =>
      authorKeys != null && holds(record, authorKeys) && reads(record);

  static bool canHold(VaultEntry entry) => switch (entry) {
    KeyEntry(:final deviceKey, :final keyType) => deviceKey == null && !(keyType?.startsWith('sk-') ?? false),
    HostEntry() ||
    GroupEntry() ||
    IdentityEntry() ||
    SnippetEntry() ||
    SnippetFolderEntry() ||
    ProxyEntry() ||
    PortForwardEntry() ||
    DatabaseEntry() ||
    KnownHostEntry() ||
    CloudLinkEntry() ||
    CloudRefreshEntry() ||
    SharedVaultNameEntry() => true,
    _ => false,
  };

  @override
  VaultEntry _admitted(VaultEntry entry) => entry is UnknownEntry || canHold(entry)
      ? entry
      : UnknownEntry(id: entry.id, type: entry.type, data: {...entry.newerFields, ...entry.dataJson()});

  @override
  _Staged _staged(VaultEntry entry, {required String editedAt}) {
    if (!canHold(entry)) throw ArgumentError.value(entry.type, 'entry', 'a shared vault cannot hold it');
    return super._staged(entry, editedAt: editedAt);
  }

  @override
  String _editTimeOf(String id) {
    var time = _clock().toUtc();
    for (final record in [_records[id], _serverCopies[id]].nonNulls) {
      final replaced = DateTime.tryParse('${_decrypt(record)?['modified_at']}')?.toUtc();
      if (replaced != null && !time.isAfter(replaced)) time = replaced.add(const Duration(milliseconds: 1));
    }
    return time.toIso8601String();
  }

  final _serverCopies = <String, StoredRecord>{};

  final refused = <String>{};

  @override
  bool isSettled(VaultEntry entry) => super.isSettled(entry) && !refused.contains(entry.id);

  int _droppedChanges = 0;
  int get droppedChanges => _droppedChanges;

  Future<void> forgetDroppedChanges() async {
    _droppedChanges = 0;
    notifyListeners();
    await _save();
  }

  Future<void> noteRefused(Iterable<String> ids) async {
    if (refused.containsAll(ids)) return;
    refused.addAll(ids);
    notifyListeners();
    await _save();
  }

  Iterable<({String id, VaultEntry? here, VaultEntry? onServer, String? author, bool newerHere})> get kept sync* {
    for (final id in serverBehind) {
      final record = _records[id]!, copy = _serverCopies[id];
      yield (
        id: id,
        here: _entries[id],
        onServer: _opened(copy),
        author: record.author,
        newerHere: copy == null || Vault._editedAfter(_decrypt(record), copy.deleted ? null : _decrypt(copy)),
      );
    }
  }

  @override
  void _keepOver(StoredRecord local, StoredRecord? remote) {
    super._keepOver(local, remote);
    if (remote == null) {
      _serverCopies.remove(local.id);
    } else {
      _serverCopies[local.id] = remote;
    }
  }

  @override
  void _merge(StoredRecord remote) {
    refused.remove(remote.id);
    final local = _records[remote.id];
    if (local == null || !local.behind || local.sameAs(remote)) return super._merge(remote);
    if (_sameContent(local, remote)) {
      _take(remote);
    } else {
      _keepOver(local, remote);
    }
  }

  bool _sameContent(StoredRecord one, StoredRecord other) {
    if (one.deleted != other.deleted) return false;
    if (one.deleted) return true;
    final a = _decrypt(one);
    return a != null && sameData(a, _decrypt(other));
  }

  void _take(StoredRecord? remote) {
    if (remote == null) return;
    _records[remote.id] = remote.copyWith(dirty: false, synced: true, behind: false);
    final entry = _opened(remote);
    if (entry == null) {
      _entries.remove(remote.id);
    } else {
      _entries[remote.id] = entry;
    }
  }

  Future<void> dropKept(Iterable<String> ids) async {
    _requireUnlocked();
    for (final id in serverBehind.intersection({...ids})) {
      _records.remove(id);
      _entries.remove(id);
      _take(_serverCopies.remove(id));
    }
    notifyListeners();
    await _save();
  }

  Future<void> sendKept(Iterable<String> ids) async {
    _requireTakesChanges();
    for (final id in serverBehind.intersection({...ids})) {
      final editedAt = _editTimeOf(id), copy = _serverCopies.remove(id), entry = _entries[id];
      final next = (copy?.version ?? 0) + 1;
      if (entry == null && copy == null) {
        _records.remove(id);
        continue;
      }
      final change = entry == null ? _tombstone(id, next) : _sealEntry(entry, next, editedAt: editedAt);
      _records[id] = change.copyWith(dirty: true, synced: copy != null, behind: false, unedited: false);
    }
    notifyListeners();
    await _save();
  }

  List<StoredRecord> resealed(Iterable<StoredRecord> fromServer, SecureKey nextKey) => [
    for (final record in fromServer)
      _resealed(record, nextKey, (team: team, vault: vaultId, generation: generation + 1)),
  ];

  StoredRecord _resealed(StoredRecord record, SecureKey key, SharedVaultPlace place) {
    final plain = _open(record);
    try {
      return _sealUnder(key, place, record.id, record.version, plain, deleted: record.deleted);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<bool> takeGeneration({
    required int generation,
    required Uint8List sealedKey,
    required String check,
    required Iterable<StoredRecord> records,
    required int cursor,
    bool afterRestore = false,
  }) async {
    _requireUnlocked();
    final key = _teamCrypto.openSharedKey(personal.memberKeys, sealedKey, check: check, team: team, vault: vaultId);
    if (key == null) return false;
    final next = (team: team, vault: vaultId, generation: generation);
    StoredRecord? underNextKey(StoredRecord record) {
      if (record.sealed == null || _decrypt(record) == null) return null;
      final resealed = _resealed(
        record,
        key,
        next,
      ).copyWith(dirty: record.dirty, synced: record.synced, behind: record.behind, unedited: record.unedited);
      return record.dirty ? resealed : resealed.withoutSignature();
    }

    final mine = {for (final record in _records.values) record.id: ?underNextKey(record)};
    final drafts = [
      for (final MapEntry(key: id, value: draft) in _unfinished.entries)
        (
          id: id,
          draft: underNextKey(draft.draft),
          changes: draft.changes == null ? null : underNextKey(draft.changes!),
        ),
    ];
    _openKey!.dispose();
    _openKey = key;
    _generation = generation;
    _sealedKey = sealedKey;
    _cursor = cursor;
    _records.clear();
    _serverCopies.clear();
    refused.clear();
    _unfinished.clear();
    for (final (:id, :draft, :changes) in drafts) {
      if (draft != null) _unfinished[id] = (draft: draft, changes: changes);
    }
    for (final remote in records) {
      if (reads(remote)) {
        _putTogether(mine.remove(remote.id), remote, afterRestore: afterRestore);
      } else {
        refused.add(remote.id);
      }
    }
    for (final record in mine.values) {
      _keepWithoutServer(record, afterRestore: afterRestore);
    }
    _openRecords();
    notifyListeners();
    await _save();
    return true;
  }

  void _putTogether(StoredRecord? local, StoredRecord remote, {required bool afterRestore}) {
    if (local == null) return _take(remote);
    final same = _sameContent(local, remote);
    if (same && (afterRestore || local.version == remote.version)) return _take(remote);
    if (_isDropped(local)) {
      _droppedChanges++;
      return _take(remote);
    }
    _records[local.id] = local;
    if (afterRestore) {
      _keepOver(local, remote);
    } else {
      _merge(remote);
    }
  }

  bool _isDropped(StoredRecord local) => local.dirty && !local.behind && !takesChanges;

  void _keepWithoutServer(StoredRecord local, {required bool afterRestore}) {
    if (local.deleted) return;
    if (_isDropped(local)) {
      _droppedChanges++;
    } else if (local.synced || afterRestore) {
      _keepOver(local, null);
    } else {
      _records[local.id] = local;
    }
  }

  @override
  Future<void> _write({Iterable<StoredRecord> adding = const []}) => _writeFile(file, {
    'format': _formatVersion,
    'team': team,
    'vault': vaultId,
    'account': account,
    'generation': _generation,
    'sealed_key': base64.encode(_sealedKey),
    'cursor': _cursor,
    'server_copies': [for (final id in serverBehind) ?_serverCopies[id]?.toJson()],
    'refused': [...refused],
    'dropped_changes': _droppedChanges,
  }, adding: adding);

  @override
  void dispose() {
    lock();
    super.dispose();
  }
}
