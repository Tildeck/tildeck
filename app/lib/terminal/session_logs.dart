import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, listEquals, visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;

import '../one_at_a_time.dart';
import '../sync/sync_engine.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/vault_crypto.dart';
import '../vault/when_unlocked.dart';
import 'log_file.dart';
import 'log_info.dart';
import 'log_note.dart';
import 'plain_logs.dart';
import 'session_log.dart';
import 'synced_logs.dart';

Future<Directory> sessionLogsDirectory() async {
  final separator = Platform.pathSeparator;
  final parent = Platform.isAndroid
      ? '${(await getApplicationSupportDirectory()).parent.path}${separator}no_backup'
      : (Platform.isWindows ? await getApplicationCacheDirectory() : await getApplicationSupportDirectory()).path;
  return Directory('$parent${separator}session_logs');
}

class SavedLog {
  const SavedLog(this.id, this._info, {required this.size, required this.writtenAt, this.recording = false})
    : isHere = true,
      isOnlyTheEnd = false;

  SavedLog._synced(SessionLogEntry log, {required String vaultId})
    : id = log.logId,
      _info = LogInfo(
        vaultId: vaultId,
        label: log.label,
        hostId: log.hostId,
        startedAt: log.startedAt,
        endedAt: log.endedAt,
        device: log.device,
        connections: log.connections,
        note: log.note,
      ),
      size = log.textBytes,
      writtenAt = log.endedAt,
      recording = false,
      isHere = false,
      isOnlyTheEnd = log.cut;

  final String id;
  final LogInfo? _info;
  final int size;
  final DateTime writtenAt;
  final bool recording;
  final bool isHere;
  final bool isOnlyTheEnd;

  String? get otherDevice => isHere ? null : _info?.device;
  bool get readable => _info != null;
  String get address => _info?.label ?? '';
  String? get hostId => _info?.hostId;
  List<String> get connections => _info?.connections ?? const [];
  LogNote get note => _info?.note ?? noLogNote;
  DateTime get startedAt => _info?.startedAt ?? writtenAt;

  String get fileName {
    String two(int n) => n.toString().padLeft(2, '0');
    final at = startedAt;
    final time = '${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}-${two(at.minute)}-${two(at.second)}';
    return '$time ${address.replaceAll(RegExp(r'[^A-Za-z0-9._@-]+'), '_')}.log';
  }
}

typedef _MovedIds = Map<String, Map<String, String>>;
typedef _LogsKeys = ({List<SecureKey> keys, _MovedIds movedIds});

class SessionLogs extends ChangeNotifier {
  SessionLogs(
    this.vault, {
    this.folder = sessionLogsDirectory,
    this.plainFolder = plainLogsDirectory,
    this.keepDays = _forever,
    bool? plainLogsEndWithVault,
  }) : _status = vault.status,
       plainLogsEndWithVault = plainLogsEndWithVault ?? Platform.isAndroid {
    vault
      ..addListener(_onVault)
      ..beforeNewVault = _beforeNewVault
      ..beforeMoving = _sealKeyFor
      ..afterMoving = _moved;
  }

  final PersonalVault vault;

  final Future<Directory> Function()? folder;
  final Future<Directory> Function() plainFolder;
  final Future<int?> Function() keepDays;
  final bool plainLogsEndWithVault;

  static Future<int?> _forever() async => null;

  static const shownAtMost = 5 * 1024 * 1024;
  static const _longestShownLine = 2000;

  VaultStatus _status;
  _LogsKeys? _logsKeys;
  File? _formerKeyFile;
  final _open = <String, SessionLog?>{};
  late final _synced = SyncedLogs(vault);
  var _shownRecords = const <SessionLogEntry>[];
  SyncEngine? _engine;
  DateTime? _lastSync;
  DateTime? _syncedAt;
  SyncAccount? _caughtUp;
  var _agreedWith = <SessionLogEntry>{};
  var _oldWaitForSync = true;

  final _keyFile = OneAtATime();
  final _infoFiles = OneAtATime();
  final _upkeep = OneAtATime();
  final _sharing = OneAtATime();
  Future<void> _erasing = Future.value();

  @override
  void dispose() {
    _disposed = true;
    vault.removeListener(_onVault);
    _engine?.removeListener(_onSync);
    _forgetKey();
    super.dispose();
  }

  var _disposed = false;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _onVault() {
    final before = _status;
    _status = vault.status;
    if (_status != VaultStatus.unlocked) {
      _forgetKey();
      _caughtUp = null;
      _oldWaitForSync = true;
    }
    if (before == VaultStatus.locked && _status == VaultStatus.unlocked) _afterUnlock().ignore();
    if (folder != null && before == VaultStatus.loading && _status == VaultStatus.missing) {
      _upkeep.run(_finishErasingAll).ignore();
    }
    final existed = before == VaultStatus.locked || before == VaultStatus.unlocked;
    if (existed && _status == VaultStatus.missing) erase();
    final records = vault.sessionLogs;
    if (listEquals(records, _shownRecords)) return;
    _shownRecords = records;
    _changed();
  }

  void shareAfterEachSyncOf(SyncEngine engine) {
    _engine = engine..addListener(_onSync);
    _onSync();
  }

  @visibleForTesting
  Future<void> get shared => _sharing.run(() async {});

  void _onSync() {
    final engine = _engine!;
    if (engine.running || engine.problem != null || engine.lastSynced == _lastSync) return;
    _lastSync = engine.lastSynced;
    if (_lastSync == null) return;
    _syncedAt = clock.now();
    if (_oldWaitForSync && vault.isUnlocked) {
      _oldWaitForSync = false;
      deleteOld().ignore();
    }
    _sharing.run(_afterSync).ignore();
  }

  static const _bookmarksAreFreshFor = Duration(minutes: 1);

  bool get _hasFreshBookmarks {
    final at = _syncedAt;
    if (at == null || _engine?.problem != null) return false;
    final age = clock.now().difference(at);
    return !age.isNegative && age < _bookmarksAreFreshFor;
  }

  Future<void> _afterSync() async {
    final account = vault.account;
    if (account == null || folder == null) return;
    await _agreeWithAllSynced();
    await _synced.deleteReplaced(_agreedWith);
    if (account.isSameSignIn(_caughtUp)) return;
    if (await _shareLastOfEachHost() && account.isSameSignIn(vault.account)) _caughtUp = account;
  }

  Future<bool> _shareLastOfEachHost() async {
    await _openKey();
    final owners = LogOwners(vault), last = <String, SavedLog>{};
    var allShared = true;
    for (final id in await _savedIds()) {
      final log = await _savedLog(id, mustBeReadable: true).onError<FileSystemException>((_, _) {
        allShared = false;
        return null;
      });
      if (log == null || !log.readable || log.recording) continue;
      if (_synced.find(id) != null || log._info!.convertedAt != null) continue;
      final host = owners.refOf(log);
      if (host != null && !(last[host]?.writtenAt.isAfter(log.writtenAt) ?? false)) last[host] = log;
    }
    for (final log in last.values) {
      if (!await _share(log.id)) allShared = false;
    }
    return allShared;
  }

  Future<void> _agreeWithAllSynced() async {
    final synced = vault.sessionLogs.toSet();
    _agreedWith = _agreedWith.intersection(synced);
    if (_agreedWith.length == synced.length) return;
    await _openKey();
    for (final log in synced.difference(_agreedWith)) {
      try {
        await _agreeWithSynced(log.logId).onError<PathNotFoundException>((_, _) {});
      } catch (e) {
        if (e is FileSystemException || !vault.isUnlocked) continue;
      }
      _agreedWith.add(log);
    }
  }

  Future<void> _agreeWithSynced(String id) async {
    final info = await _infoOf(id);
    if (info.synced && info.note == _synced.find(id)?.note) return;
    await _changeInfo(id, (info) => info.copyWith(note: _synced.find(id)?.note, synced: true));
  }

  Future<bool> _share(String id) => _takePlaceOfLast(id).onError<FileSystemException>((_, _) => false);

  Future<bool> _takePlaceOfLast(String id) async {
    final vaultId = vault.vaultId;
    await _openKey();
    final log = await _savedLog(id, mustBeReadable: true);
    final info = log?._info;
    if (log == null || info == null || log.recording || info.synced || info.convertedAt != null) return true;
    if (!_isLastOfItsHost(log)) return true;
    final end = await _endOf(id, atLeast: SyncedLogs.longestText);
    final text = SyncedLogs.endOf(end.text);
    await _agreeWithAllSynced();
    final note = (await _infoOf(id)).note;
    final account = vault.account;
    if (!_isOpen(vaultId) || account == null || !_isLastOfItsHost(log)) return true;
    final hostId = LogOwners(vault).refOf(log)!;
    if (!_agreedWith.containsAll(_synced.replaceableOf(hostId))) return false;
    await _synced.putLast(
      SessionLogEntry(
        id: vault.newId(),
        logId: id,
        hostId: hostId,
        label: info.label,
        startedAt: info.startedAt,
        endedAt: log.writtenAt,
        device: info.device ?? account.deviceName,
        connections: [
          for (final connection in info.connections)
            if (vault.entry<ConnectionLogEntry>(connection) != null) connection,
        ],
        note: note,
        textBytes: text.bytes,
        cut: end.cut || text.cut,
        damaged: end.damaged,
        gzippedText: text.gzipped,
      ),
    );
    if (_synced.find(id) != null) await _agreeWithSynced(id);
    return true;
  }

  bool _isLastOfItsHost(SavedLog log) => switch (LogOwners(vault).refOf(log)) {
    final host? => _synced.wouldBeLast(host, log.writtenAt),
    null => false,
  };

  Future<void> _afterUnlock() async {
    if (folder == null) return;
    _upkeep.run(_catchUp).ignore();
    await deleteOld();
  }

  Future<void> _catchUp() async {
    await _finishErasing();
    await _deleteHalves().then((_) {}, onError: (_) {});
    await _finishErasingPlainLogs();
    await _encryptPlainLogs();
  }

  Future<File> _fileOf(String name) async => File('${(await folder!()).path}${Platform.pathSeparator}$name');
  Future<File> _keyFileOf(String vaultId) => _fileOf('key-$vaultId.json');
  Future<File> _infoFileOf(String id) => _fileOf('$id.json');
  Future<File> _textFileOf(String id) => _fileOf('$id.log');

  static Future<void> _writeWhole(File file, Map<String, Object?> json) async {
    await file.parent.create(recursive: true);
    final fresh = File('${file.path}.tmp');
    await fresh.writeAsString(jsonEncode(json), flush: true);
    await fresh.rename(file.path);
  }

  static Future<void> _deleteIfThere(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      return;
    }
  }

  static void _dispose(_LogsKeys? logsKeys) {
    for (final key in logsKeys?.keys ?? const <SecureKey>[]) {
      key.dispose();
    }
  }

  void _forgetKey() {
    _dispose(_logsKeys);
    _logsKeys = null;
  }

  _LogsKeys get _held => _logsKeys ?? (throw StateError('the logs key is not open'));

  Future<void> _openKey({bool create = false}) => _keyFile.run(() async {
    if (_logsKeys != null) return;
    if (!vault.isUnlocked) throw StateError('the vault is locked');
    final vaultId = vault.vaultId;
    final file = await _keyFileOf(vaultId);
    final exists = await file.exists();
    if (exists) {
      final text = await file.readAsBytes();
      if (!_isOpen(vaultId)) throw StateError('the vault is locked');
      if ((_logsKeys = _keysIn(text, vault)) != null) return;
    }
    if (!create) return;
    if (exists) await _setAside(file);
    final _LogsKeys made = (keys: [vault.crypto.newLogKey()], movedIds: const {});
    try {
      await _writeKeys(file, vault, made);
      if (!_isOpen(vaultId)) throw StateError('the vault is locked');
    } catch (_) {
      _dispose(made);
      rethrow;
    }
    _logsKeys = made;
  });

  bool _isOpen(String vaultId) => vault.isUnlocked && vault.vaultId == vaultId;

  static _LogsKeys? _keysIn(Uint8List text, PersonalVault vault) {
    final keys = <SecureKey>[];
    try {
      final json = jsonDecode(utf8.decode(text)) as Map<String, dynamic>;
      final movedIds = {
        for (final MapEntry(:key, :value) in (json['moved_ids'] as Map<String, dynamic>? ?? const {}).entries)
          key: (value as Map<String, dynamic>).cast<String, String>(),
      };
      for (final sealed in [json['key'], ...json['more_keys'] as List? ?? const []]) {
        keys.add(vault.openLogsKey(Sealed.fromJson(sealed as Map<String, dynamic>)));
      }
      return (keys: keys, movedIds: movedIds);
    } catch (_) {
      _dispose((keys: keys, movedIds: const {}));
      return null;
    }
  }

  static Future<void> _writeKeys(File file, PersonalVault vault, _LogsKeys logsKeys) {
    final [key, ...more] = [for (final key in logsKeys.keys) vault.sealLogsKey(key).toJson()];
    return _writeWhole(file, {
      'v': 1,
      'key': key,
      if (more.isNotEmpty) 'more_keys': more,
      if (logsKeys.movedIds.isNotEmpty) 'moved_ids': logsKeys.movedIds,
    });
  }

  static Future<void> _setAside(File file) => file.rename('${file.path}.${VaultCrypto.newId()}');

  Future<void> _sealKeyFor(PersonalVault next, Map<String, String> movedIds) async {
    if (folder == null) return;
    await _openKey();
    if (_logsKeys == null) return;
    final file = await _keyFileOf(next.vaultId);
    final exists = await file.exists();
    final there = exists ? _keysIn(await file.readAsBytes(), next) : null;
    try {
      if (exists && there == null) await _setAside(file);
      await _writeKeys(file, next, (
        keys: [..._held.keys, ...?there?.keys],
        movedIds: {
          ...?there?.movedIds,
          for (final MapEntry(key: former, value: ids) in _held.movedIds.entries)
            if (former != next.vaultId)
              former: {...movedIds, for (final MapEntry(:key, :value) in ids.entries) key: movedIds[value] ?? value},
          vault.vaultId: movedIds,
        },
      ));
    } finally {
      _dispose(there);
    }
    _formerKeyFile = await _keyFileOf(vault.vaultId);
  }

  void _moved({required bool brought}) {
    _forgetKey();
    if (!brought) erase();
    if (_formerKeyFile case final file?) _deleteIfThere(file).ignore();
    _formerKeyFile = null;
  }

  Future<SessionLog> start({required String label, String? hostId, DateTime? at}) async {
    if (folder == null) throw StateError('nowhere to keep logs');
    await _erasing;
    await _finishErasing();
    await _openKey(create: true);
    final id = VaultCrypto.newId();
    final info = LogInfo(
      vaultId: vault.vaultId,
      label: label,
      hostId: hostId,
      startedAt: at ?? clock.now(),
      device: vault.account?.deviceName,
    );
    final (:key, :wrapped) = _newLogKey(id);
    void forget() {
      _open.remove(id);
      key.dispose();
      _changed();
    }

    _open[id] = null;
    final SessionLog log;
    try {
      log = SessionLog(
        await LogWriter.create(await _textFileOf(id), vault.crypto, key, id),
        info,
        save: (info) => _saveInfo(id, key, wrapped, info),
        discard: () => _deleteFiles(id),
        onClosed: () {
          forget();
          _shareClosed(id).ignore();
        },
      );
    } catch (_) {
      forget();
      rethrow;
    }
    _open[id] = log;
    try {
      await _saveInfo(id, key, wrapped, info);
      if (!_isOpen(info.vaultId)) throw StateError('the vault is locked');
    } catch (_) {
      await log.close();
      rethrow;
    }
    deleteOld().ignore();
    _changed();
    return log;
  }

  Future<void> _shareClosed(String id) => _sharing.run(() async {
    if (vault.account != null && !await _share(id)) _caughtUp = null;
  });

  Future<void> closeAll() async {
    await Future.wait([for (final log in _open.values.nonNulls.toList()) log.close()]);
  }

  ({SecureKey key, Sealed wrapped}) _newLogKey(String id) {
    final logsKey = _held.keys.first, key = vault.crypto.newLogKey();
    return (key: key, wrapped: vault.crypto.wrapLogKey(logsKey, key, id));
  }

  Future<void> _saveInfo(String id, SecureKey key, Sealed wrapped, LogInfo info) {
    final json = _sealedInfo(id, key, wrapped, info);
    return _infoFiles.run(() async => _writeWhole(await _infoFileOf(id), json));
  }

  Map<String, Object?> _sealedInfo(String id, SecureKey key, Sealed wrapped, LogInfo info) => {
    'v': 1,
    'key': wrapped.toJson(),
    'info': vault.crypto.sealLogInfo(key, id, utf8.encode(jsonEncode(info.toJson()))).toJson(),
  };

  Future<T> _withLog<T>(String id, T Function(SecureKey key, Sealed wrapped, LogInfo info) use) async {
    final json = jsonDecode(utf8.decode(await (await _infoFileOf(id)).readAsBytes())) as Map<String, dynamic>;
    final wrapped = Sealed.fromJson(json['key'] as Map<String, dynamic>);
    final key = _unwrapped(wrapped, id);
    try {
      final info = vault.crypto.openLogInfo(key, id, Sealed.fromJson(json['info'] as Map<String, dynamic>));
      return use(key, wrapped, _here(LogInfo.fromJson(jsonDecode(utf8.decode(info)) as Map<String, dynamic>)));
    } finally {
      key.dispose();
    }
  }

  SecureKey _unwrapped(Sealed wrapped, String id) {
    for (final logsKey in _held.keys) {
      try {
        return vault.crypto.unwrapLogKey(logsKey, wrapped, id);
      } on DecryptionFailed {
        continue;
      }
    }
    throw const DecryptionFailed();
  }

  LogInfo _here(LogInfo info) => switch (_logsKeys?.movedIds[info.vaultId]) {
    final ids? => info.movedTo(vault.vaultId, ids),
    null => info,
  };

  Future<LogInfo> _infoOf(String id) => _infoFiles.run(() => _withLog(id, (_, _, info) => info));

  Future<SecureKey> _keyOf(String id) async {
    await _openKey();
    return _infoFiles.run(() => _withLog(id, (key, _, _) => key.copy()));
  }

  static final _infoName = RegExp(r'^([0-9a-f-]{36})\.json$');

  Future<List<String>> _namesIn(Directory dir) async => [
    if (await dir.exists())
      await for (final entry in dir.list(followLinks: false))
        entry.path.substring(entry.path.lastIndexOf(Platform.pathSeparator) + 1),
  ];

  Future<List<String>> _savedIds() async => [
    for (final name in await _namesIn(await folder!())) ?_infoName.firstMatch(name)?.group(1),
  ];

  Future<List<SavedLog>> saved() async {
    if (folder == null) return const [];
    await _openKey().onError<FileSystemException>((_, _) {});
    final here = [
      for (final id in await _savedIds())
        if (await _savedLog(id) case final log?)
          if (_synced.find(id) == null || log.recording || log.readable && await _textOpens(id)) log,
    ];
    final idsHere = {for (final log in here) log.id};
    return [
      ...here,
      for (final log in _synced.all)
        if (!idsHere.contains(log.logId)) SavedLog._synced(log, vaultId: vault.vaultId),
    ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  }

  Future<bool> _textOpens(String id) async {
    try {
      await (await (await _textFileOf(id)).open()).close();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Future<SavedLog?> _savedLog(String id, {bool mustBeReadable = false}) async {
    final file = await (await _textFileOf(id)).stat();
    if (file.type != FileSystemEntityType.file) return null;
    if (_open[id] case final log?) {
      return SavedLog(id, _here(log.info), size: file.size, writtenAt: log.lastOutput, recording: true);
    }
    if (!vault.isUnlocked) throw StateError('the vault is locked');
    LogInfo? info;
    try {
      info = await _infoOf(id);
    } on PathNotFoundException {
      return null;
    } catch (e) {
      if (!vault.isUnlocked || mustBeReadable && e is FileSystemException) rethrow;
    }
    final inVault = _synced.find(id)?.note;
    return SavedLog(
      id,
      info?.copyWith(note: inVault),
      size: file.size,
      writtenAt: info?.endedAt ?? file.modified,
    );
  }

  Future<LogNote> noteOf(SavedLog log) async =>
      _open[log.id]?.info.note ?? _synced.find(log.id)?.note ?? (await _infoOf(log.id)).note;

  Future<LogNote> changeNote(SavedLog log, {bool? bookmarked, String? comment}) async {
    if (_open[log.id] case final open?) return open.changeNote(bookmarked: bookmarked, comment: comment);
    LogNote changed(LogNote now) => (bookmarked: bookmarked ?? now.bookmarked, comment: comment ?? now.comment);
    final id = log.id;
    if (log.isHere && _synced.find(id) == null) {
      final here = await _changeInfo(id, (info) => info.copyWith(note: changed(_synced.find(id)?.note ?? info.note)));
      if (_synced.find(id) == null) return here.note;
    }
    final inVault = _synced.find(id) ?? (throw StateError('the log is gone'));
    final note = changed(inVault.note);
    await _synced.changeNote(id, note);
    if (log.isHere) await _agreeWithSynced(id).then((_) {}, onError: (_) {});
    return note;
  }

  Future<LogInfo> _changeInfo(String id, LogInfo Function(LogInfo info) change) async {
    await _openKey();
    return _infoFiles.run(() async {
      final (info, json) = await _withLog(id, (key, wrapped, info) {
        final changed = change(info);
        return (changed, _sealedInfo(id, key, wrapped, changed));
      });
      await _writeWhole(await _infoFileOf(id), json);
      return info;
    });
  }

  Future<int> delete(Iterable<SavedLog> logs) async {
    final gone = <String>{};
    for (final log in logs) {
      if (_open.containsKey(log.id)) continue;
      await _deleteFiles(log.id).then((_) => gone.add(log.id), onError: (_) => false);
    }
    var left = logs.length - gone.length;
    try {
      await _synced.delete(gone);
    } catch (_) {
      left = logs.length;
    }
    _changed();
    return left;
  }

  Future<void> _deleteFiles(String id) => _infoFiles.run(() => _deleteFilesNow(id));

  Future<void> _deleteFilesNow(String id) async {
    await _deleteIfThere(await _infoFileOf(id));
    await _deleteIfThere(await _textFileOf(id)).then((_) {}, onError: (_) {});
  }

  Future<void> deleteOld() => _upkeep.run(() async {
    var deleted = false;
    final days = await keepDays();
    if (folder == null || days == null || !vault.isUnlocked) return;
    final oldest = clock.now().subtract(Duration(days: days));
    await _openKey();
    for (final id in await _savedIds()) {
      final file = await (await _textFileOf(id)).stat();
      await _infoFiles
          .run(() async {
            if (_open.containsKey(id)) return;
            final info = await _withLog(id, (_, _, info) => info);
            final keptFrom = info.convertedAt ?? info.endedAt ?? file.modified;
            final synced = _synced.find(id);
            final note = synced?.note ?? info.note;
            if (note.bookmarked || !keptFrom.isBefore(oldest)) return;
            if ((synced != null || info.synced) && vault.account != null && !_hasFreshBookmarks) {
              _oldWaitForSync = true;
              return;
            }
            await _deleteFilesNow(id);
            deleted = true;
          })
          .then((_) {}, onError: (_) {});
    }
    if (deleted) _changed();
  });

  Future<void> _deleteHalves() async {
    for (final name in await _namesIn(await folder!())) {
      final id = name.split('.').first;
      if (id.startsWith('key-')) continue;
      if (name.endsWith('.tmp')) {
        if (!_open.containsKey(id)) await _infoFiles.run(() async => _deleteIfThere(await _fileOf(name)));
      } else if (_isLogFile(name)) {
        await _infoFiles.run(() async {
          if (_open.containsKey(id)) return;
          final text = await (await _textFileOf(id)).stat();
          final whole = text.type == FileSystemEntityType.file && text.size > 0;
          if (!whole || !await (await _infoFileOf(id)).exists()) await _deleteFilesNow(id);
        });
      }
    }
  }

  static bool _isLogFile(String name) => RegExp(r'^[0-9a-f-]{36}\.(json|log)$').hasMatch(name);

  Future<void> _encryptPlainLogs() async {
    if (await (await _plainLogsOfFormerVault).exists()) return;
    final folder = await plainFolder();
    await _deleteLeftovers(folder).then((_) {}, onError: (_) {});
    final logs = await PlainLog.allIn(folder);
    if (logs.isEmpty) return;
    await _openKey(create: true);
    final vaultId = vault.vaultId, owners = PlainLogOwners(vault);
    for (final log in logs) {
      if (!_isOpen(vaultId)) return;
      await _encrypt(log, owners, vaultId).then((_) {}, onError: (_) {});
    }
  }

  Future<void> _encrypt(PlainLog plain, PlainLogOwners owners, String vaultId) async {
    final id = VaultCrypto.newId(), saved = await plain.connections();
    final info = LogInfo(
      vaultId: vaultId,
      label: owners.addressOf(plain),
      hostId: owners.hostOf(plain, saved),
      startedAt: plain.startedAt,
      endedAt: plain.writtenAt,
      connections: saved ?? owners.connectionsDuring(plain),
      note: await plain.note(),
      convertedAt: clock.now(),
    );
    final (:key, :wrapped) = _newLogKey(id);
    try {
      final writer = await LogWriter.create(await _textFileOf(id), vault.crypto, key, id);
      try {
        await for (final piece in plain.file.openRead()) {
          if (!_isOpen(vaultId)) throw StateError('the vault is locked');
          await writer.add(Uint8List.fromList(piece));
        }
      } finally {
        await writer.close(flush: true);
      }
      if (writer.isEmpty) {
        await plain.delete();
        return await _deleteFiles(id);
      }
      final encrypted = openLogFile(await _textFileOf(id), vault.crypto, key, id);
      if (!await _isSame(encrypted, plain.file)) throw const DamagedLog();
      await _saveInfo(id, key, wrapped, info);
      await _infoOf(id);
      await plain.delete();
      _changed();
    } catch (_) {
      await _deleteFiles(id);
      rethrow;
    } finally {
      key.dispose();
    }
  }

  static Future<bool> _isSame(Stream<Uint8List> encrypted, File plain) async {
    final original = await plain.open();
    try {
      await for (final piece in encrypted) {
        if (!listEquals(piece, await original.read(piece.length))) return false;
      }
      return (await original.read(1)).isEmpty;
    } finally {
      await original.close();
    }
  }

  Future<void> erase() async {
    if (folder == null) return;
    final closed = _markErasing().then((_) => closeAll());
    _erasing = closed.then((_) => _upkeep.run(_deleteEncryptedLogs)).then((_) {}, onError: (_) {});
    final plainLogsGone = closed.then((_) => _upkeep.run(_deletePlainLogs)).then((_) {}, onError: (_) {});
    await _erasing;
    _changed();
    await plainLogsGone;
  }

  Future<void> _markErasing() async {
    final marker = await _eraseMarker;
    await marker.create(recursive: true).then((_) {}, onError: (_) {});
  }

  Future<File> get _eraseMarker => _fileOf('erasing');
  Future<File> get _erasePlainLogsMarker => _fileOf('erasing-plain-logs');

  Future<void> _beforeNewVault() async {
    if (folder == null) return;
    await _erasing;
    await _upkeep.run(() async {
      await _finishErasingAll();
      await _keepPlainLogsOutOfNewVault();
    });
  }

  Future<File> get _plainLogsOfFormerVault => _fileOf('plain-logs-of-a-former-vault');

  Future<void> _keepPlainLogsOutOfNewVault() async {
    final plain = await _plainLogsWithinReach();
    if (plain.isEmpty) return;
    if (!plainLogsEndWithVault) return _neverEncryptPlainLogs();
    await _tryEach(plain, (log) => log.delete());
  }

  static Future<void> _tryEach<T>(Iterable<T> all, Future<void> Function(T one) delete) async {
    (Object, StackTrace)? failure;
    for (final one in all) {
      try {
        await delete(one);
      } catch (e, at) {
        failure ??= (e, at);
      }
    }
    if (failure case (final e, final at)) Error.throwWithStackTrace(e, at);
  }

  Future<List<PlainLog>> _plainLogsWithinReach() async {
    try {
      return await PlainLog.allIn(await plainFolder());
    } on Exception {
      if (plainLogsEndWithVault) rethrow;
      await _neverEncryptPlainLogs();
      return const [];
    }
  }

  Future<void> _neverEncryptPlainLogs() async => (await _plainLogsOfFormerVault).create(recursive: true);

  Future<void> _finishErasing() async {
    if (await (await _eraseMarker).exists()) await _deleteEncryptedLogs();
  }

  Future<void> _finishErasingAll() async {
    await _finishErasing();
    await _finishErasingPlainLogs();
  }

  Future<void> _finishErasingPlainLogs() async {
    if (await (await _erasePlainLogsMarker).exists()) await _deletePlainLogs();
  }

  Future<void> _deleteLeftovers(Directory folder) async =>
      _tryEach(await PlainLog.leftoversIn(folder), (file) => file.delete());

  Future<void> _deletePlainLogs() async {
    Future<bool> ofThisVault() async => !await (await _plainLogsOfFormerVault).exists();
    await _tryEach(
      [
        () async => _tryEach(await _plainLogsWithinReach(), (log) => log.delete()),
        () async => _deleteLeftovers(await plainFolder()),
      ],
      (step) async {
        if (await ofThisVault()) await step();
      },
    );
    await _deleteIfThere(await _erasePlainLogsMarker);
  }

  Future<void> _deleteEncryptedLogs() async {
    final marker = await _eraseMarker, plainLogsMarker = await _erasePlainLogsMarker;
    final formerVaultMarker = await _plainLogsOfFormerVault;
    final kept = {marker.path, plainLogsMarker.path, formerVaultMarker.path};
    final names = await _namesIn(marker.parent);
    names.sort((a, b) => (b.startsWith('key-') ? 1 : 0) - (a.startsWith('key-') ? 1 : 0));
    try {
      await _tryEach(names, (name) async {
        final file = await _fileOf(name);
        if (!kept.contains(file.path)) await _infoFiles.run(() => _deleteIfThere(file));
      });
    } finally {
      _forgetKey();
    }
    if (!await formerVaultMarker.exists()) await plainLogsMarker.create();
    await _deleteIfThere(marker);
  }

  Stream<(SavedLog, String)> containing(String text, List<SavedLog> logs) =>
      _matchAfterEachPiece(text.trim().toLowerCase(), logs).where((match) => match != null).cast();

  static const _before = 60, _after = 160;

  Stream<(SavedLog, String)?> _matchAfterEachPiece(String wanted, List<SavedLog> logs) async* {
    if (wanted.isEmpty) return;
    for (final log in logs) {
      try {
        var earlier = '';
        await for (final piece in const Utf8Decoder(allowMalformed: true).bind(_bytesOf(log))) {
          final text = earlier + piece;
          final folded = text.toLowerCase();
          final at = folded.indexOf(wanted);
          if (at >= 0) {
            yield (log, _around(folded.length == text.length ? text : folded, at, wanted.length));
            break;
          }
          earlier = text.substring(max(0, text.length - wanted.length - _before));
          yield null;
        }
      } catch (_) {
        continue;
      }
    }
  }

  static String _around(String text, int at, int length) {
    final lineEnd = text.indexOf('\n', at);
    final start = max(at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1, at - _before);
    final end = min(lineEnd < 0 ? text.length : lineEnd, at + length + _after);
    return _withoutHalfCharacters(text.substring(start, end)).trim();
  }

  static String _withoutHalfCharacters(String text) => utf8.decode(utf8.encode(text));

  Future<SessionLogEntry?> _onlySynced(SavedLog log) async =>
      _open.containsKey(log.id) || log.isHere && await (await _infoFileOf(log.id)).exists()
      ? null
      : _synced.find(log.id);

  Stream<Uint8List> _bytesOf(SavedLog log) async* {
    if (await _onlySynced(log) case final synced?) {
      yield SyncedLogs.textOf(synced);
      if (synced.damaged) throw const DamagedLog();
      return;
    }
    final id = log.id;
    await _open[id]?.flush();
    final key = await _keyOf(id);
    try {
      yield* openLogFile(await _textFileOf(id), vault.crypto, key, id);
    } finally {
      key.dispose();
    }
  }

  Stream<List<int>> copyOf(SavedLog log, {void Function()? onDamaged}) =>
      _bytesOf(log).handleError((Object _) => onDamaged?.call(), test: (e) => e is DamagedLog);

  Future<({String text, bool cut, bool onlySynced, bool damaged})> read(SavedLog log) async {
    if (await _onlySynced(log) case final synced?) {
      return (text: _shown(SyncedLogs.textOf(synced)), cut: synced.cut, onlySynced: true, damaged: synced.damaged);
    }
    final end = await _endOf(log.id, atLeast: shownAtMost);
    return (
      text: _shown(end.cut ? fromWholeLine(end.text) : end.text),
      cut: end.cut,
      onlySynced: false,
      damaged: end.damaged,
    );
  }

  Future<({Uint8List text, bool cut, bool damaged})> _endOf(String id, {required int atLeast}) async {
    await _open[id]?.flush();
    final key = await _keyOf(id);
    try {
      return await openEndOfLogFile(await _textFileOf(id), vault.crypto, key, id, atLeast: atLeast);
    } finally {
      key.dispose();
    }
  }

  static String _shown(Uint8List text) => utf8.decode(text, allowMalformed: true).split('\n').map(_folded).join('\n');

  static String _folded(String line) {
    if (line.length <= _longestShownLine) return line;
    final characters = line.runes.toList();
    return [
      for (var i = 0; i < characters.length; i += _longestShownLine)
        String.fromCharCodes(characters, i, min(i + _longestShownLine, characters.length)),
    ].join('\n');
  }
}

class LogOwners {
  const LogOwners(this._vault);

  final PersonalVault _vault;

  HostPlace? hostOf(SavedLog log) => _vault.placeOf(refOf(log));

  String? refOf(SavedLog log) => [
    log.hostId,
    for (final id in log.connections) _vault.entry<ConnectionLogEntry>(id)?.hostId,
  ].map(_vault.refNow).nonNulls.where((ref) => _vault.placeOf(ref) != null).firstOrNull;

  SavedLog? logOf(ConnectionLogEntry connection, List<SavedLog> newestFirst) =>
      newestFirst.where((log) => log.connections.contains(connection.id)).firstOrNull;
}
