part of 'vault.dart';

class PersonalVault extends Vault {
  PersonalVault({required Future<VaultCrypto> crypto, required this.resolveFile, super.clock})
    : _cryptoFuture = crypto,
      super._();

  final Future<VaultCrypto> _cryptoFuture;
  VaultCrypto? _crypto;

  @override
  VaultCrypto get crypto => _crypto!;

  final Future<File> Function() resolveFile;

  static const formatVersion = 2;

  @override
  VaultStatus status = VaultStatus.loading;

  VaultProblem? problem;

  File? _file;
  KdfParams? _kdf;
  Sealed? _wrapPw;
  Sealed? _sealedAccount;
  SyncAccount? _account;

  Sealed? _sealedLastAccount;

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

  @override
  void _forgetContents() {
    super._forgetContents();
    _kdf = null;
    _wrapPw = null;
    _sealedAccount = _sealedLastAccount = null;
    _account = null;
    _wrapBio = _protectedBio = null;
  }

  @override
  StoredRecord _seal(String id, int version, Uint8List plain, {bool deleted = false}) => StoredRecord(
    id: id,
    version: version,
    deleted: deleted,
    sealed: crypto.encryptRecord(_heldKey, _vaultId!, id, version, plain),
  );

  @override
  Uint8List _open(StoredRecord record) =>
      crypto.decryptRecord(_heldKey, _vaultId!, record.id, record.version, record.sealed!);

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
    beforeForgettingKey?.call();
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

  List<SharedVault> _sharedVaults = const [];

  List<SharedVault> get sharedVaults => [
    for (final shared in _sharedVaults)
      if (shared.status == VaultStatus.unlocked) shared,
  ];

  void showShared(List<SharedVault> vaults) {
    _sharedVaults = vaults;
    notifyListeners();
  }

  List<Vault> get allVaults => [this, ...sharedVaults];

  Vault? vaultWith(String? sharedId) =>
      sharedId == null ? this : sharedVaults.where((shared) => shared.vaultId == sharedId).firstOrNull;

  HostPlace? placeOf(String? hostRef) {
    if (hostRef == null) return null;
    return _placeAt(hostRef) ??
        switch (_movedHosts[hostRef]) {
          final moved? => _placeAt(moved),
          null => null,
        };
  }

  HostPlace? _placeAt(String hostRef) {
    final [...vault, id] = hostRef.split('/');
    final place = vaultWith(vault.firstOrNull), host = place?.entry<HostEntry>(id);
    return host == null ? null : (vault: place!, host: host);
  }

  Iterable<ReaderKnownHostEntry> get readerKnownHosts => _of<ReaderKnownHostEntry>();

  KeyEntry? ownKeyFor(SharedVault shared, String hostId) => entry<KeyEntry>(ownKeyChoiceFor(shared, hostId)?.keyId);

  OwnKeyForSharedHostEntry? ownKeyChoiceFor(SharedVault shared, String hostId) => _of<OwnKeyForSharedHostEntry>()
      .where(
        (choice) => choice.ownAccount == shared.account && choice.vault == shared.vaultId && choice.hostId == hostId,
      )
      .firstOrNull;

  Future<void> rememberOwnKey(SharedVault shared, String hostId, String? keyId) async {
    final choice = ownKeyChoiceFor(shared, hostId);
    if (choice?.keyId == keyId) return;
    await putAll(
      [
        if (keyId != null)
          OwnKeyForSharedHostEntry(
            id: choice?.id ?? newId(),
            ownAccount: shared.account,
            vault: shared.vaultId,
            hostId: hostId,
            keyId: keyId,
          ),
      ],
      deleting: [if (keyId == null) ?choice?.id],
    );
  }

  OwnSignInForSharedHostEntry? ownSignInFor(SharedVault shared, String hostId) =>
      _ownSignInsFor(shared.account, shared.vaultId, hostId).firstOrNull;

  List<OwnSignInForSharedHostEntry> _ownSignInsFor(String account, String sharedVault, String hostId) => [
    for (final signIn in _of<OwnSignInForSharedHostEntry>())
      if (signIn.ownAccount == account && signIn.vault == sharedVault && signIn.hostId == hostId) signIn,
  ]..sort((a, b) => a.id.compareTo(b.id));

  Future<OwnSignInForSharedHostEntry?> keepOwnSignIn(
    OwnSignInForSharedHostEntry signIn, {
    required KnownHost? serverKey,
    required OwnSignInForSharedHostEntry? replacing,
  }) async {
    _requireUnlocked();
    final kept = _ownSignInsFor(signIn.ownAccount, signIn.vault, signIn.hostId), current = kept.firstOrNull;
    final changedSince = current?.id != replacing?.id || !sameData(current?.dataJson(), replacing?.dataJson());
    if (changedSince) return replacing;
    final next = signIn.keptAs(current?.id ?? newId(), serverKey: serverKey);
    if (kept.length == 1 && sameData(current!.dataJson(), next.dataJson())) return current;
    await putAll([next], deleting: [for (final other in kept.skip(1)) other.id]);
    return next;
  }

  HostPlace latestOf(HostPlace place) => placeOf(place.vault.refTo(place.host.id)) ?? place;

  final _movedHosts = <String, String>{};

  String? refNow(String? hostRef) =>
      hostRef == null || _placeAt(hostRef) != null ? hostRef : _movedHosts[hostRef] ?? hostRef;

  void hostsMoved(Map<String, String> newRefs) => _movedHosts
    ..updateAll((_, ref) => newRefs[ref] ?? ref)
    ..addAll(newRefs);

  bool hasLost(String hostRef) => switch (refNow(hostRef)!.split('/')) {
    [final shared, final id] => vaultWith(shared)?.isDeletedForSure(id) ?? false,
    _ => placeOf(hostRef) == null,
  };

  Iterable<OwnKeyForSharedHostEntry> get ownKeysForSharedHosts => _of<OwnKeyForSharedHostEntry>();

  final beforeMovingHosts = <Future<void> Function()>{};
  Future<Set<Vault>> Function()? refreshNow;
  void Function()? beforeForgettingKey;
  void Function()? onOtherAccount;
  Future<void> Function()? beforeNewVault;
  Future<void> Function(PersonalVault next, Map<String, String> movedIds)? beforeMoving;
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
      final next = PersonalVault(crypto: _cryptoFuture, resolveFile: resolveFile, clock: _clock)
        .._crypto = _crypto
        .._vaultId = vaultId
        .._kdf = kdf
        .._wrapPw = wrapPw
        .._vaultKey = vaultKey
        .._cursor = cursor
        .._setAccount(account)
        .._records.addAll({for (final record in records) record.id: record.copyWith(dirty: false, synced: true)})
        .._openRecords();
      merge = mergeEntries(
        mine: bringEntries ? [..._entries.values.where((entry) => entry is! EntryOfOneAccount)] : const [],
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
      beforeForgettingKey?.call();
      _becomes(next);
      afterMoving?.call(brought: bringEntries);
    });
    return (added: merge.add.length, already: merge.already);
  }

  void _becomes(PersonalVault next) {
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

  void _openWith(SecureKey vaultKey) {
    _vaultKey = vaultKey;
    _openRecords();
    _account = null;
    if (_sealedAccount != null) {
      try {
        final plain = crypto.decryptLocal(vaultKey, _vaultId!, _sealedAccount!);
        _account = SyncAccount.fromJson(jsonDecode(utf8.decode(plain)) as Map<String, dynamic>);
        plain.fillRange(0, plain.length, 0);
      } catch (_) {
        _sealedAccount = null;
      }
    }
    status = VaultStatus.unlocked;
    notifyListeners();
  }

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
    _wrapBio = _protectedBio = null;
    _openWith(vaultKey);
    _signInTo(account);
    await _save();
    notifyListeners();
  }

  Sealed wrapWith(SecureKey keyEncryptionKey) => crypto.wrapVaultKey(keyEncryptionKey, _requireUnlocked(), _vaultId!);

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

  bool get biometricEnabled => _wrapBio != null;

  bool get biometricTakesScreenLock => biometricEnabled && _bioTakesScreenLock;

  Sealed? get biometricProtectedKey => _protectedBio;

  Future<void> enableBiometric(SecureKey bk, {Sealed? protectedKey, bool screenLock = false}) async {
    final vaultKey = _requireUnlocked();
    await _saveBiometric(crypto.wrapVaultKeyForBiometric(bk, vaultKey, _vaultId!), protectedKey, screenLock);
  }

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

  void lock() {
    if (status != VaultStatus.unlocked) return;
    _finishEditing();
    beforeForgettingKey?.call();
    _vaultKey?.dispose();
    _vaultKey = null;
    _entries.clear();
    _account = null;
    status = VaultStatus.locked;
    notifyListeners();
  }

  static const historyLimit = 200;

  Future<void> logConnection(ConnectionLogEntry entry) async {
    await put(entry);
    final old = [for (final e in history.skip(historyLimit)) e.id];
    if (old.isNotEmpty) await putAll(const [], deleting: old);
  }

  Iterable<JoinedTeamEntry> get joinedTeams => _of<JoinedTeamEntry>();
  Iterable<TeamContactEntry> get teamContacts => _of<TeamContactEntry>();

  Iterable<StoredRecord> get recordsForBackup => _records.values.where(
    (record) => !record.deleted && record.sealed != null && _entries[record.id] is! EntryOfOneAccount,
  );

  VaultEntry? openBackedUp(StoredRecord record) => _opened(record);

  @override
  PersonalVault get personal => this;

  KdfParams get kdf => _kdf!;
  Sealed get wrapPw => _wrapPw!;

  SyncAccount? get account => _account;

  bool get hasAccount => _sealedAccount != null;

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

  String? _lastServer() {
    final account = _account, sealed = _sealedLastAccount;
    if (account != null) return account.server;
    if (sealed == null) return null;
    try {
      final plain = crypto.decryptLocal(_vaultKey!, _vaultId!, sealed);
      return (jsonDecode(utf8.decode(plain)) as Map<String, dynamic>)['server'] as String?;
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
      if (_account != null) _sealedLastAccount = _sealLocal({'server': _account!.server});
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
    final elsewhere = newAccount || _lastServer() != account.server;
    _sealedLastAccount = null;
    _setAccount(account);
    _cursor = 0;
    if (!elsewhere) return;
    onOtherAccount?.call();
    for (final entry in _of<EntryOfOneAccount>().toList()) {
      _records.remove(entry.id);
      _entries.remove(entry.id);
    }
    _records.updateAll((_, record) => _startedOver(record));
  }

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

  Sealed wrapForRecovery(SecureKey recoveryWrapKey) =>
      crypto.wrapVaultKeyForRecovery(recoveryWrapKey, _requireUnlocked(), _vaultId!);

  MemberKeys get memberKeys => _memberKeys ??= TeamCrypto(crypto.sodium).memberKeys(_heldKey);

  Sealed sealLogsKey(SecureKey logsKey) => crypto.wrapLogsKey(_heldKey, logsKey, _vaultId!);

  SecureKey openLogsKey(Sealed wrapped) => crypto.unwrapLogsKey(_heldKey, wrapped, _vaultId!);

  SecureKey get _heldKey => _vaultKey ?? (throw StateError('the vault is locked'));

  @override
  SecureKey _requireUnlocked() {
    final key = _vaultKey;
    if (status != VaultStatus.unlocked || key == null) throw StateError('the vault is locked');
    return key;
  }

  @override
  Future<void> _write({Iterable<StoredRecord> adding = const []}) async => _writeFile(await _vaultFile, {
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
  }, adding: adding);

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
