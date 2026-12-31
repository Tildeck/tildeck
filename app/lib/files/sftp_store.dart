import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../ssh/reconnection.dart';
import '../ssh/shared_connection.dart';
import '../ssh/ssh_connector.dart' show ConnectException, ConnectProblem, droppedConnection, lostConnection;
import 'entry.dart';
import 'file_store.dart';
import 'pace.dart';

typedef _Owner = (int? user, int? group);

class _OwnDraft {
  _OwnDraft(SftpFile this.file, {required this.isEmpty}) : owner = _ownerOf(file);

  SftpFile? file;
  bool isEmpty;
  Future<_Owner?> owner;

  static Future<_Owner?> _ownerOf(SftpFile file) async {
    try {
      final attrs = await file.stat();
      return (attrs.userID, attrs.groupID);
    } catch (_) {
      return null;
    }
  }

  void changedOwner() => owner = _ownerOf(file!);
}

class SftpStore extends FileStore {
  SftpStore(this._open, {this.onClose, bool Function()? autoReconnect}) : autoReconnect = autoReconnect ?? (() => true);

  final Future<SftpClient> Function() _open;

  final VoidCallback? onClose;

  final bool Function() autoReconnect;

  @override
  late final Reconnection reconnection = Reconnection(
    allowed: () => autoReconnect() && wasConnected,
    again: () => connect(attended: false).ignore(),
    changed: _connectionChanged,
  );

  bool wasConnected = false;
  bool attended = true;

  SftpClient? _sftp;
  Future<SftpClient>? _opening;
  int _attempt = 0;
  int _holds = 0;
  final _ownDrafts = <String, _OwnDraft>{};

  @override
  bool get isLocal => false;

  @override
  bool get connected => _sftp != null;

  bool get opening => _opening != null;

  @override
  bool get reconnecting => reconnection.waiting != null || (opening && wasConnected);

  @override
  bool get cutOff => !connected && !opening && reconnection.problem != null;

  void _connectionChanged() {
    for (final listener in onConnection.toList()) {
      listener(this);
    }
  }

  void cancelReconnect() {
    reconnection.stop();
    _connectionChanged();
  }

  @override
  Object get connection => switch (_sftp) {
    null => this,
    final sftp => connectionOf(sftp) ?? this,
  };

  @override
  void hold() => _holds++;

  @override
  void release() {
    if (--_holds > 0) return;
    disconnect();
  }

  void disconnect() {
    reconnection.stop();
    reconnection.problem = null;
    final sftp = _sftp;
    if (sftp == null && _opening == null) return;
    _sftp = null;
    _opening = null;
    for (final own in _ownDrafts.values) {
      own.file = null;
    }
    _attempt++;
    if (sftp != null) {
      sftp.close().ignore();
      if (connectionOf(sftp) case final connection?) releaseConnection(connection);
    }
    onClose?.call();
  }

  Future<SftpClient> connect({bool attended = true}) async {
    if (_sftp case final open?) return open;
    if (_opening case final opening?) return opening;
    reconnection.stop();
    this.attended = attended;
    final opening = _opening = _connect(++_attempt);
    if (wasConnected) _connectionChanged();
    try {
      final sftp = await opening;
      _settled(opening, null);
      return sftp;
    } catch (e) {
      _settled(opening, e);
      rethrow;
    }
  }

  void _settled(Future<SftpClient> opening, Object? failure) {
    if (!identical(_opening, opening)) return;
    _opening = null;
    if (failure != null) {
      reconnection.lost(switch (failure) {
        ConnectException(:final problem) => problem,
        FileProblemException() => null,
        _ => problemOf(failure) == FileProblem.disconnected ? ConnectProblem.disconnected : null,
      }, repeatable: failure is! ConnectException || failure.repeatable);
    }
    _connectionChanged();
  }

  Future<SftpClient> _connect(int attempt) async {
    final sftp = await _open();
    final connection = connectionOf(sftp);
    try {
      await sftp.handshake;
    } on SftpAbortError {
      if (connection == null) rethrow;
      if (connection.isClosed) throw lostConnection(connection);
      onClose?.call();
      throw const FileProblemException(FileProblem.noSftp);
    }
    if (attempt != _attempt) {
      sftp.close().ignore();
      throw const FileProblemException(FileProblem.disconnected);
    }
    _sftp = sftp;
    wasConnected = true;
    reconnection.connected();
    if (connection != null) holdConnection(connection);
    connection?.done.then((_) => _dropped(sftp), onError: (_) => _dropped(sftp)).ignore();
    if (_holds <= 0) disconnect();
    return sftp;
  }

  void _dropped(SftpClient sftp) {
    if (identical(_sftp, sftp)) lost();
  }

  @protected
  void lost() {
    final drop = droppedConnection(switch (_sftp) {
      final sftp? => connectionOf(sftp),
      null => null,
    });
    disconnect();
    reconnection.lost(drop.problem, repeatable: drop.repeatable);
    _connectionChanged();
  }

  Future<T> _run<T>(Future<T> Function(SftpClient sftp) action, {String at = ''}) async {
    final sftp = await connect();
    try {
      return await action(sftp);
    } catch (e) {
      throw _failed(sftp, e, at);
    }
  }

  Object _failed(SftpClient sftp, Object e, String at) {
    final known = asFileProblem(e);
    if (identical(known, e)) return e;
    final problem = problemOf(e);
    if (problem == FileProblem.disconnected) _dropped(sftp);
    return problem == FileProblem.notFound ? FileProblemException(missing(at)) : known;
  }

  Future<T> _tellingFull<T>(SftpClient sftp, String folder, Future<T> Function() writing) async {
    try {
      return await writing();
    } on SftpStatusError catch (e) {
      if (e.code == SftpStatusCode.failure && await _isFull(sftp, folder)) {
        throw const FileProblemException(FileProblem.noSpace);
      }
      rethrow;
    }
  }

  Future<bool> _isFull(SftpClient sftp, String folder) async {
    try {
      final disk = await sftp.statvfs(folder);
      if (disk.totalBlocks == 0) return false;
      final noNamesLeft = disk.totalInodes > 0 && disk.freeInodesForNonRoot == 0;
      return noNamesLeft || disk.freeBlocksForNonRoot * disk.fundamentalBlockSize < unsureTail;
    } on SftpError {
      return false;
    }
  }

  @override
  String join(String folder, String name) => joinRemote(folder, name);

  @override
  String parent(String path) => parentOf(path);

  @override
  String safeName(String name) {
    if (name.isEmpty || name == '.' || name == '..') return '_';
    return name.replaceAll('/', '_').replaceAll('\u0000', '_');
  }

  @override
  Future<String> home() => _run((sftp) => sftp.absolute('.'));

  @override
  Future<List<RemoteEntry>> list(String folder) => _run((sftp) async {
    final names = await sftp.listdir(folder);
    return Future.wait([
      for (final n in names)
        if (n.filename != '.' && n.filename != '..') _followed(sftp, _entry(folder, n)),
    ]);
  }, at: folder);

  Future<RemoteEntry> _followed(SftpClient sftp, RemoteEntry entry) async {
    if (!entry.isLink) return entry;
    try {
      final target = await sftp.stat(entry.path);
      return _entryOf(
        entry.path,
        target,
        isLink: true,
        owner: target.userID == entry.ownerId ? entry.owner : null,
        group: target.groupID == entry.groupId ? entry.group : null,
      );
    } on SftpStatusError {
      return RemoteEntry(
        name: entry.name,
        path: entry.path,
        isDirectory: false,
        isLink: true,
        modified: entry.modified,
        owner: entry.owner,
        group: entry.group,
      );
    }
  }

  static final _longname = RegExp(r'^\S{10,}\s+\d+\s+(\S+)\s+(\S+)\s');

  static RemoteEntry _entry(String folder, SftpName n) {
    final owners = _longname.firstMatch(n.longname);
    return _entryOf(joinRemote(folder, n.filename), n.attr, owner: owners?[1], group: owners?[2]);
  }

  static bool _isSpecial(SftpFileAttrs attrs) => switch (attrs.type) {
    SftpFileType.pipe || SftpFileType.socket || SftpFileType.characterDevice || SftpFileType.blockDevice => true,
    _ => false,
  };

  static const _anyMode = 0xfff;
  static const _ownerWrites = 0x80;
  static const _setIdOrSticky = 0xe00;

  static RemoteEntry _entryOf(String path, SftpFileAttrs attrs, {bool isLink = false, String? owner, String? group}) =>
      RemoteEntry(
        name: path.substring(path.lastIndexOf('/') + 1),
        path: path,
        isDirectory: attrs.isDirectory,
        isLink: isLink || attrs.isSymbolicLink,
        isSpecial: _isSpecial(attrs),
        size: attrs.size,
        modified: attrs.modifyTime == null ? null : DateTime.fromMillisecondsSinceEpoch(attrs.modifyTime! * 1000),
        permissions: attrs.mode == null ? null : attrs.mode!.value & _anyMode,
        owner: owner ?? attrs.userID?.toString(),
        group: group ?? attrs.groupID?.toString(),
        ownerId: attrs.userID,
        groupId: attrs.groupID,
      );

  @override
  Future<RemoteEntry?> info(String path) => _run((sftp) async {
    try {
      return await _followed(sftp, _entryOf(path, await sftp.stat(path, followLink: false)));
    } on SftpStatusError catch (e) {
      if (e.code == SftpStatusCode.noSuchFile) return null;
      rethrow;
    }
  });

  @override
  Future<String> realPath(String path) => _run((sftp) => sftp.absolute(path), at: path);

  @override
  Future<void> createFolder(String path, {int? permissions}) => _run(
    (sftp) => _tellingFull(
      sftp,
      parentOf(path),
      () => sftp.mkdir(path, permissions == null ? null : SftpFileAttrs(mode: SftpFileMode.value(permissions | 0x1c0))),
    ),
  );

  @override
  Future<void> setFolderPermissions(String path, int permissions) => _run((sftp) async {
    try {
      final now = (await sftp.stat(path)).mode?.value;
      if (now == null || now & 0x1ff == permissions & 0x1ff) return;
      final mode = now & _setIdOrSticky | permissions & 0x1ff;
      await sftp.setStat(path, SftpFileAttrs(mode: SftpFileMode.value(mode)));
    } on SftpStatusError catch (e) {
      if (!_refused(e)) rethrow;
    }
  });

  @override
  Future<void> rename(String from, String to) => _run((sftp) => sftp.rename(from, to), at: from);

  @override
  Future<void> removeFile(String path) => _run((sftp) => sftp.remove(path), at: path);

  @override
  Future<void> removeFolder(String path) => _run((sftp) => sftp.rmdir(path), at: path);

  Future<void> setPermissions(String path, int mode) =>
      _run((sftp) => sftp.setStat(path, SftpFileAttrs(mode: SftpFileMode.value(mode & _anyMode))), at: path);

  Future<({int free, int total})?> space(String path) => _run((sftp) async {
    try {
      final fs = await sftp.statvfs(path);
      final total = fs.totalBlocks * fs.fundamentalBlockSize;
      return total <= 0 ? null : (free: fs.freeBlocksForNonRoot * fs.fundamentalBlockSize, total: total);
    } on SftpExtensionError {
      return null;
    } on SftpStatusError {
      return null;
    }
  });

  static const _chunk = 32 * 1024;
  static const _chunksAtOnce = Pace.most ~/ _chunk;

  @override
  int get unsureTail => _chunk * _chunksAtOnce;

  @override
  Stream<Uint8List> read(String path, {int offset = 0}) async* {
    final sftp = await connect();
    final lane = PaceLane(Pace.of(connectionOf(sftp) ?? sftp));
    SftpFile? file;
    try {
      file = await sftp.open(path);
      final size = (await file.stat()).size ?? 0;
      final sizeIsUntold = size == 0;
      final chunks = sizeIsUntold ? file.read(offset: offset, chunkSize: _chunk) : _pieces(file, lane, offset, size);
      await for (final chunk in chunks) {
        yield chunk;
      }
    } catch (e) {
      throw _failed(sftp, e, path);
    } finally {
      lane.close();
      file?.close().ignore();
    }
  }

  static Stream<Uint8List> _pieces(SftpFile file, PaceLane lane, int offset, int size) async* {
    final ahead = Queue<(int, Future<Uint8List>)>();
    var next = offset;
    while (true) {
      while (next < size && ahead.length < _chunksAtOnce) {
        final length = min(_chunk, size - next);
        ahead.add((length, _piece(file, lane, next, length)..ignore()));
        next += length;
      }
      if (ahead.isEmpty) return;
      final (length, reply) = ahead.removeFirst();
      final piece = await reply;
      if (piece.isNotEmpty) yield piece;
      final endedEarly = piece.length < length;
      if (endedEarly) return;
    }
  }

  static Future<Uint8List> _piece(SftpFile file, PaceLane lane, int offset, int length) async {
    final turn = await lane.turn(length);
    var answered = false;
    try {
      final piece = BytesBuilder(copy: false);
      await file.read(offset: offset, length: length, chunkSize: length, maxPendingRequests: 1).forEach(piece.add);
      answered = true;
      return piece.takeBytes();
    } finally {
      lane.ended(turn, answered: answered);
    }
  }

  @override
  Future<void> write(
    Draft draft,
    Stream<Uint8List> data, {
    required int offset,
    required void Function(int written) onProgress,
    required StopSignal stop,
  }) => _run(
    (sftp) => _tellingFull(sftp, parentOf(draft.path), () async {
      final (own, file) = await _openOf(sftp, draft);
      if (offset == 0 && !draft.inPlace && !own.isEmpty) await file.setStat(SftpFileAttrs(size: 0));
      own.isEmpty = false;
      final lane = PaceLane(Pace.of(connectionOf(sftp) ?? sftp));
      final writes = <Future<void>>{};
      Object? failure;
      var sent = 0, written = 0;
      try {
        await pump(data, (chunk) async {
          for (var at = 0; at < chunk.length; at += _chunk) {
            final piece = Uint8List.sublistView(chunk, at, min(at + _chunk, chunk.length));
            final turn = await lane.turn(piece.length);
            if (failure case final failure?) {
              lane.ended(turn, answered: false);
              throw failure;
            }
            late final Future<void> write;
            write = file
                .writeBytes(piece, offset: offset + sent, chunkSize: _chunk)
                .then((_) => onProgress(written += piece.length))
                .onError((Object e, _) => failure ??= e)
                .whenComplete(() {
                  writes.remove(write);
                  lane.ended(turn, answered: failure == null);
                });
            writes.add(write);
            sent += piece.length;
          }
        }, stop);
        await Future.wait(writes);
        if (failure case final failure?) throw failure;
      } catch (_) {
        _closeDraft(draft).ignore();
        rethrow;
      } finally {
        lane.close();
      }
    }),
  );

  static bool _refused(SftpStatusError e) => problemOf(e) != FileProblem.disconnected;

  static Future<String> _written(SftpClient sftp, String target, RemoteEntry? replaces) async =>
      replaces != null && replaces.isLink ? await sftp.absolute(target) : target;

  Future<(_OwnDraft, SftpFile)> _openOf(SftpClient sftp, Draft draft) async {
    final own = _ownDrafts[draft.path];
    if (own?.file case final file?) return (own!, file);
    final owner = await own?.owner;
    if (own == null || owner == null) throw const FileProblemException(FileProblem.failed);
    final file = await _openUnlessRedirected(sftp, draft.path, owner, otherwise: FileProblem.failed);
    own
      ..file = file
      ..isEmpty = false;
    return (own, file);
  }

  static Future<SftpFile> _openUnlessRedirected(
    SftpClient sftp,
    String path,
    _Owner owner, {
    required FileProblem otherwise,
  }) async {
    final file = await sftp.open(path, mode: SftpFileOpenMode.write);
    try {
      final opened = _entryOf(path, await file.stat());
      final named = _entryOf(path, await sftp.stat(path, followLink: false));
      if (_isSameFile(opened, named) && (opened.ownerId, opened.groupId) == owner) return file;
      throw FileProblemException(otherwise);
    } catch (_) {
      file.close().ignore();
      rethrow;
    }
  }

  static bool _isSameFile(RemoteEntry opened, RemoteEntry named) =>
      !named.isLink &&
      !opened.isDirectory &&
      !opened.isSpecial &&
      opened.size == named.size &&
      opened.ownerId == named.ownerId &&
      opened.groupId == named.groupId;

  @override
  Future<RemoteEntry?> leftOf(Draft draft) => _run((sftp) async {
    await _closeDraft(draft);
    try {
      final (_, file) = await _openOf(sftp, draft);
      return _entryOf(draft.path, await file.stat());
    } on FileProblemException {
      return null;
    } on SftpStatusError catch (e) {
      if (_refused(e)) return null;
      rethrow;
    }
  });

  Future<void> _closeDraft(Draft draft) async {
    final own = _ownDrafts[draft.path];
    final file = own?.file;
    own?.file = null;
    await file?.close();
  }

  static Future<void> _giveOwner(SftpFile file, RemoteEntry like) async {
    if (like.ownerId == null) return;
    final mine = await file.stat();
    if (mine.userID == like.ownerId && mine.groupID == like.groupId) return;
    await file.setStat(SftpFileAttrs(userID: like.ownerId, groupID: like.groupId));
  }

  static Future<void> _setMode(SftpFile file, int mode) => file.setStat(SftpFileAttrs(mode: SftpFileMode.value(mode)));

  @override
  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions}) => _run((sftp) async {
    final real = await _written(sftp, target, replaces);
    return _tellingFull(sftp, parentOf(real), () => _newDraft(sftp, target, real, replaces, permissions));
  });

  Future<Draft> _newDraft(SftpClient sftp, String target, String real, RemoteEntry? replaces, int? permissions) async {
    final path = joinRemote(parentOf(real), draftName());
    final mode = replaces?.permissions ?? permissions;
    final SftpFile file;
    try {
      file = await sftp.open(path, mode: SftpFileOpenMode.write | SftpFileOpenMode.create | SftpFileOpenMode.exclusive);
    } on SftpStatusError catch (e) {
      if (!_refused(e) || replaces == null || mode == null) rethrow;
      return _draftInPlace(sftp, real, replaces, mode);
    }
    var draft = Draft(path, target, replaces: replaces);
    if (mode != null) {
      try {
        if (replaces != null) await _giveOwner(file, replaces);
        await _setMode(file, mode & 0x1ff | _ownerWrites);
        draft = Draft(path, target, permissions: mode, replaces: replaces, hasRightsOf: replaces);
      } on SftpStatusError catch (e) {
        if (!_refused(e)) rethrow;
        if (replaces != null) {
          file.close().ignore();
          await sftp.remove(path).catchError((Object _) {});
          return _draftInPlace(sftp, real, replaces, mode);
        }
      }
    }
    _ownDrafts[path] = _OwnDraft(file, isEmpty: true);
    return draft;
  }

  Future<Draft> _draftInPlace(SftpClient sftp, String real, RemoteEntry replaces, int mode) async {
    final draft = Draft(real, real, inPlace: true, permissions: mode, replaces: replaces)
      ..mustNotCost(await info(real));
    final file = await _openUnlessRedirected(sftp, real, (
      replaces.ownerId,
      replaces.groupId,
    ), otherwise: FileProblem.changed);
    _closeDraft(draft).ignore();
    _ownDrafts[real] = _OwnDraft(file, isEmpty: false);
    return draft;
  }

  @override
  Future<String> commit(Draft draft, int length) => _run((sftp) async {
    if (draft.inPlace) {
      final (_, file) = await _openOf(sftp, draft);
      await file.setStat(SftpFileAttrs(size: length));
      if (draft.permissions case final mode? when mode & _setIdOrSticky != 0) {
        await _setMode(file, mode).catchError((Object _) {});
      }
      await _closeDraft(draft);
      _ownDrafts.remove(draft.path);
      return draft.target;
    }
    final target = await _written(sftp, draft.target, draft.replaces);
    final there = await info(target);
    draft.mustNotCost(there);
    if (there != null && there.isLink) throw const FileProblemException(FileProblem.changed);
    await _finishRights(sftp, draft, there ?? draft.replaces);
    await _closeDraft(draft);
    if (draft.replaces != null && (await sftp.handshake).extensions['posix-rename@openssh.com'] != '1') {
      await _swap(sftp, draft.path, target);
    } else {
      await sftp.rename(draft.path, target);
    }
    _ownDrafts.remove(draft.path);
    final wasRedirected = (await info(target))?.isLink ?? false;
    if (wasRedirected) throw const FileProblemException(FileProblem.failed);
    return target;
  });

  Future<void> _finishRights(SftpClient sftp, Draft draft, RemoteEntry? replaced) async {
    final changed = replaced?.permissions != null && !replaced!.sharesRightsWith(draft.hasRightsOf);
    final mode = changed ? replaced.permissions : draft.permissions;
    if (mode == null) return;
    final isReady = !changed && mode & (_setIdOrSticky | _ownerWrites) == _ownerWrites;
    if (isReady) return;
    final (own, file) = await _openOf(sftp, draft);
    if (changed) {
      await _giveOwner(file, replaced);
      own.changedOwner();
    }
    await _setMode(file, mode);
  }

  static Future<void> _swap(SftpClient sftp, String path, String target) async {
    final original = joinRemote(parentOf(target), draftName());
    try {
      await sftp.rename(target, original);
    } on SftpStatusError catch (e) {
      if (e.code != SftpStatusCode.noSuchFile) rethrow;
      return sftp.rename(path, target);
    }
    try {
      await sftp.rename(path, target);
    } catch (_) {
      await sftp.rename(original, target);
      rethrow;
    }
    await sftp.remove(original).catchError((Object _) {});
  }

  @override
  Future<void> discard(Draft draft) async {
    _closeDraft(draft).ignore();
    _ownDrafts.remove(draft.path);
    if (draft.inPlace) return;
    await _run((sftp) async {
      try {
        await sftp.remove(draft.path);
      } on SftpStatusError catch (e) {
        if (e.code != SftpStatusCode.noSuchFile) rethrow;
      }
    });
  }
}
