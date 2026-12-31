import 'dart:async';
import 'dart:math' show max, min;

import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter/foundation.dart';

import '../one_at_a_time.dart';
import '../ssh/reconnection.dart';
import '../ssh/ssh_connector.dart' show ConnectException, ConnectProblem;
import 'copied_files.dart';
import 'entry.dart';
import 'file_store.dart';

enum TransferDirection { upload, download, copy }

enum TransferState { queued, running, paused, interrupted, done, skipped, failed, cancelled }

enum ConflictAnswer { replace, keepBoth, skip }

class Conflict {
  Conflict._({
    required this.name,
    required this.isFolder,
    required this.canReplace,
    required this.isOneOfSeveral,
    this.incoming,
    this.existing,
  });

  final String name;
  final bool isFolder;

  final bool canReplace;
  final bool isOneOfSeveral;
  final RemoteEntry? incoming;
  final RemoteEntry? existing;
  final _answer = Completer<(ConflictAnswer, bool)>();

  bool get answered => _answer.isCompleted;

  void answer(ConflictAnswer answer, {bool forRest = false}) {
    if (!_answer.isCompleted) _answer.complete((answer, forRest));
  }
}

class _Batch {
  _Batch(this.size);

  final int size;
  ConflictAnswer? _files;
  ConflictAnswer? _folders;
  final questions = OneAtATime();

  ConflictAnswer? known(Conflict conflict) {
    final answer = conflict.isFolder ? _folders : _files;
    return answer == ConflictAnswer.replace && !conflict.canReplace ? null : answer;
  }

  void remember(Conflict conflict, ConflictAnswer answer) => conflict.isFolder ? _folders = answer : _files = answer;
}

class _Stopped implements Exception {
  const _Stopped();
}

class _Job {
  _Job(this.source, this.target, {required this.mayExist});

  RemoteEntry source;
  String target;
  final bool mayExist;

  bool settled = false;
  RemoteEntry? existing;
  Draft? draft;
  int offset = 0;
  String? halfWritten;
  bool repeated = false;
  bool done = false;
  bool skipped = false;
  FileProblem? problem;
}

class Transfer {
  Transfer({
    required this.name,
    required this.direction,
    required this.from,
    required this.to,
    required this.folder,
    required this.entry,
    this.fromLabel = '',
    this.toLabel = '',
    this.total,
  });

  final String name;
  final TransferDirection direction;
  final FileStore from;
  final FileStore to;

  Iterable<({String label, FileStore store})> get servers => [
    if (!from.isLocal) (label: fromLabel, store: from),
    if (!to.isLocal) (label: toLabel, store: to),
  ];

  final String folder;
  final RemoteEntry entry;
  final String fromLabel;
  final String toLabel;
  var _batch = _Batch(1);

  TransferState state = TransferState.queued;
  FileProblem? problem;
  ConnectProblem? connectProblem;
  Conflict? question;

  String? result;

  String? leftover;

  int? total;
  int get done => _jobs?.fold<int>(0, (sum, job) => sum + job.offset) ?? _shownDone;
  int _shownDone = 0;

  int files = 1;
  int get filesDone => _jobs?.where((job) => job.done).length ?? 0;
  int get filesFailed => _jobs?.where((job) => job.problem != null).length ?? 0;

  int leftOut = 0;

  List<_Job>? _jobs;

  String? get halfWritten => _jobs?.map((job) => job.halfWritten).nonNulls.firstOrNull;

  Iterable<Draft> get _drafts => [
    for (final job in _jobs ?? const <_Job>[])
      if (job.draft case final draft? when !job.done && !draft.inPlace) draft,
  ];

  final _folderPermissions = <String, int>{};

  String? _made;
  StopSignal _stop = StopSignal();
  TransferState? _stopAs;
  bool _holding = false;
  bool _goesOn = true;
  final _speed = <(int, int)>[];
  static final _clock = Stopwatch()..start();
  var _finished = Completer<Transfer>();

  Future<Transfer> get finished => _finished.future;

  bool get active => switch (state) {
    TransferState.queued || TransferState.running || TransferState.paused => true,
    _ => false,
  };
  bool get canPause => state == TransferState.running || state == TransferState.queued;
  bool get canResume => state == TransferState.paused || state == TransferState.interrupted;
  bool get canRetry => state == TransferState.failed || (state == TransferState.cancelled && halfWritten != null);
  bool get canCancel => active || state == TransferState.interrupted;

  bool get reconnecting =>
      state == TransferState.interrupted && _goesOn && servers.any((server) => server.store.reconnecting);

  Reconnection? get reconnection =>
      reconnecting ? servers.firstWhere((server) => server.store.reconnecting).store.reconnection : null;

  double? get progress => total == null || total == 0 ? null : (done / total!).clamp(0, 1);

  int? get speed {
    if (state != TransferState.running || _speed.length < 2) return null;
    final (firstAt, firstDone) = _speed.first;
    final (lastAt, lastDone) = _speed.last;
    final elapsed = lastAt - firstAt;
    return elapsed < 500 || lastDone < firstDone ? null : (lastDone - firstDone) * 1000 ~/ elapsed;
  }

  Duration? get timeLeft {
    final pace = speed, all = total;
    if (pace == null || pace == 0 || all == null) return null;
    return Duration(seconds: ((all - done).clamp(0, all) / pace).ceil());
  }

  void _measure() {
    final now = _clock.elapsedMilliseconds;
    if (_speed.isNotEmpty && now - _speed.last.$1 < 200) return;
    _speed.add((now, done));
    while (now - _speed.first.$1 > 5000 && _speed.length > 2) {
      _speed.removeAt(0);
    }
  }

  @visibleForTesting
  void show({required TransferState state, int done = 0, FileProblem? problem, int files = 1}) {
    this.state = state;
    this.problem = problem;
    this.files = files;
    _shownDone = done;
  }
}

class _Found {
  final folders = <(String, RemoteEntry)>[];
  final files = <(String, RemoteEntry)>[];
  int leftOut = 0;

  void addAll(_Found other) {
    folders.addAll(other.folders);
    files.addAll(other.files);
    leftOut += other.leftOut;
  }
}

class _FolderWalk {
  _FolderWalk(this._transfer);

  final Transfer _transfer;
  final _followed = <String>{};

  FileStore get _from => _transfer.from;

  Future<_Found> below(String folder, String relative) async {
    if (_transfer._stop.asked) throw const _Stopped();
    final found = _Found();
    for (final entry in await _from.list(folder)) {
      final path = relative.isEmpty ? entry.name : '$relative/${entry.name}';
      final isBroken = entry.isLink && !entry.isDirectory && entry.size == null;
      if (entry.isSpecial || isBroken) {
        found.leftOut++;
      } else if (!entry.isDirectory) {
        found.files.add((path, entry));
      } else if (!entry.isLink) {
        found
          ..folders.add((path, entry))
          ..addAll(await below(entry.path, path));
      } else if (await _behind(entry, path, folder) case final inside?) {
        found
          ..folders.add((path, entry))
          ..addAll(inside);
      } else {
        found.leftOut++;
      }
    }
    return found;
  }

  Future<_Found?> _behind(RemoteEntry link, String relative, String folder) async {
    String whole(String path) => _from.nameKey(_from.join(path, ''));
    try {
      if (_followed.isEmpty) _followed.add(whole(await _from.realPath(_transfer.entry.path)));
      final here = whole(await _from.realPath(folder));
      final target = whole(await _from.realPath(link.path));
      final unresolved = target == whole(link.path);
      if (unresolved || here.startsWith(target) || !_followed.add(target)) return null;
      return await below(link.path, relative);
    } on FileProblemException catch (e) {
      if (e.problem == FileProblem.disconnected) rethrow;
      return null;
    }
  }
}

class TransferCenter extends ChangeNotifier {
  TransferCenter();

  static final TransferCenter instance = TransferCenter();

  static const maxRunning = 3;

  static const _filesAtOnce = 8;

  final transfers = <Transfer>[];
  final copied = ValueNotifier<CopiedFiles?>(null);
  int _running = 0;
  int _lastTold = 0;

  List<Transfer> get active => transfers.where((t) => t.active).toList();
  List<Transfer> get running => transfers.where((t) => t.state == TransferState.running).toList();
  Transfer? get waitingForAnswer => transfers.where((t) => t.question != null).firstOrNull;
  final _undeleted = <String>{};
  final _taken = <(Object?, String), Future<void>>{};
  Set<String> get unfinishedHere => {
    ..._undeleted,
    for (final transfer in transfers) ...transfer.to.undeleted,
    for (final transfer in transfers)
      for (final draft in transfer._drafts)
        if (isDraft(draft.path)) ?transfer.to.addressHere(draft.path),
  };
  bool get hasEnded => transfers.any((t) => !t.canCancel);

  List<Transfer> copy(
    List<RemoteEntry> entries, {
    required FileStore from,
    required FileStore to,
    required String folder,
    String fromLabel = '',
    String toLabel = '',
  }) {
    final batch = _Batch(entries.length);
    final started = [
      for (final entry in entries)
        Transfer(
          name: entry.name,
          direction: switch ((from.isLocal, to.isLocal)) {
            (true, false) => TransferDirection.upload,
            (false, true) => TransferDirection.download,
            _ => TransferDirection.copy,
          },
          from: from,
          to: to,
          folder: folder,
          entry: entry,
          fromLabel: fromLabel,
          toLabel: toLabel,
          total: entry.isDirectory ? null : entry.size,
        ).._batch = batch,
    ];
    transfers.insertAll(0, started);
    from.onConnection.add(_connectionChanged);
    to.onConnection.add(_connectionChanged);
    for (final transfer in started) {
      _hold(transfer);
    }
    _next();
    _tell();
    return started;
  }

  void _hold(Transfer t) {
    if (t._holding) return;
    t._holding = true;
    t.from.hold();
    t.to.hold();
  }

  void _letGo(Transfer t) {
    if (!t._holding) return;
    t._holding = false;
    t.from.release();
    t.to.release();
  }

  void _next() {
    while (_running < maxRunning) {
      final next = transfers.reversed
          .where((t) => t.state == TransferState.queued && !t.servers.any((s) => s.store.reconnection?.waiting != null))
          .firstOrNull;
      if (next == null) return;
      _running++;
      next
        ..state = TransferState.running
        ..problem = null
        ..connectProblem = null
        .._speed.clear()
        .._stopAs = null
        .._stop = StopSignal();
      unawaited(_run(next));
    }
  }

  void pause(Transfer t) {
    if (!t.canPause) return;
    if (t.state == TransferState.queued) {
      t.state = TransferState.paused;
      _tell();
      return;
    }
    t._stopAs = TransferState.paused;
    t._stop.ask();
  }

  void _connectionChanged(FileStore store) {
    if (store.cutOff) _stopOn(store);
    _goOn();
    _next();
    _tell();
  }

  void _stopOn(FileStore store) {
    final waits = store.reconnection?.waiting != null;
    for (final t in transfers.where((t) => t.from == store || t.to == store).toList()) {
      final stops = switch (t.state) {
        TransferState.running => t._stopAs == null,
        TransferState.queued => !waits,
        _ => false,
      };
      if (stops) _interrupt(t);
    }
  }

  void _interrupt(Transfer t) {
    t.problem = FileProblem.disconnected;
    if (t.state == TransferState.running) {
      t._stopAs = TransferState.interrupted;
      t._stop.ask();
    } else {
      _end(t, TransferState.interrupted);
    }
  }

  void _goOn() {
    for (final t in transfers.where((t) => t.state == TransferState.interrupted && t._goesOn).toList()) {
      if (t.servers.every((server) => server.store.connected)) {
        _resume(t);
      } else {
        final failure = t.servers.map((server) => server.store.reconnection?.failure).nonNulls.firstOrNull;
        t.connectProblem = failure ?? t.connectProblem;
        if (!t.reconnecting) _finish(t);
      }
    }
  }

  void resume(Transfer t) {
    if (!t.canResume && !t.canRetry) return;
    for (final server in t.servers) {
      server.store.reconnection
        ?..stop()
        ..attempt = 0;
    }
    _resume(t);
  }

  void _resume(Transfer t) {
    if (t._finished.isCompleted) t._finished = Completer();
    for (final job in t._jobs ?? const <_Job>[]) {
      job.problem = null;
    }
    t
      ..state = TransferState.queued
      .._goesOn = true;
    _hold(t);
    _next();
    _tell();
  }

  Future<void> cancel(Transfer t) async {
    if (!t.canCancel) return;
    if (t.state == TransferState.running) {
      t._stopAs = TransferState.cancelled;
      t._stop.ask();
      await t.finished;
      return;
    }
    t._goesOn = false;
    await _discardDrafts(t);
    _end(t, TransferState.cancelled);
  }

  void disconnectAll() {
    for (final t in transfers.where((t) => t.active || t.reconnecting).toList()) {
      t._goesOn = false;
      _interrupt(t);
    }
  }

  Future<void> cancelAll() async {
    await Future.wait([for (final t in transfers.toList()) cancel(t)]);
    clearEnded();
  }

  void clearEnded() {
    transfers.removeWhere((t) => !t.canCancel);
    _tell();
  }

  void remove(Transfer t) {
    if (t.canCancel) return;
    transfers.remove(t);
    _tell();
  }

  Future<void> _run(Transfer t) async {
    var ending = TransferState.done;
    try {
      final jobs = t._jobs ?? await _plan(t);
      if (jobs == null) {
        ending = TransferState.skipped;
      } else {
        final waiting = jobs.where((job) => !job.done).toList();
        final lanes = [for (var i = 0; i < _filesAtOnce && i < waiting.length; i++) _work(t, waiting)];
        await Future.wait(lanes);
        _checkStopped(t);
        t.problem = jobs.map((job) => job.problem).nonNulls.firstOrNull;
        if (t.problem != null) {
          ending = TransferState.failed;
        } else if (!t.entry.isDirectory && jobs.single.skipped) {
          ending = TransferState.skipped;
        } else {
          await _setFolderPermissions(t);
        }
      }
    } on _Stopped {
      ending = t._stopAs!;
    } catch (e) {
      t
        ..problem = problemOf(e)
        ..connectProblem = e is ConnectException ? e.problem : null;
      ending = t._stopAs ?? (t.problem == FileProblem.disconnected ? TransferState.interrupted : TransferState.failed);
    }
    if (ending == TransferState.failed || ending == TransferState.cancelled) await _discardDrafts(t);
    _running--;
    _end(t, ending);
    _next();
  }

  void _end(Transfer t, TransferState state) {
    t
      ..state = state
      ..question = null;
    if (state == TransferState.paused) {
      _tell();
      return;
    }
    if (state != TransferState.interrupted && state != TransferState.failed) t.problem = null;
    if (!t.reconnecting) _finish(t);
    t.to.changed(t.folder);
    _goOn();
    _tell();
  }

  void _finish(Transfer t) {
    _undeleted.addAll(t.to.undeleted);
    _letGo(t);
    if (!t._finished.isCompleted) t._finished.complete(t);
  }

  Future<void> _discardDrafts(Transfer t) async {
    for (final job in t._jobs ?? const <_Job>[]) {
      if (!job.done) await _discard(t, job);
    }
  }

  Future<void> _discard(Transfer t, _Job job) async {
    final draft = job.draft;
    if (draft == null) return;
    final address = isDraft(draft.path) ? t.to.addressHere(draft.path) : null;
    if (address != null) _undeleted.add(address);
    job
      ..draft = null
      ..offset = 0;
    if (draft.inPlace) {
      if (t.to.connected) await t.to.discard(draft).catchError((Object _) {});
      return;
    }
    try {
      if (!t.to.connected) throw const FileProblemException(FileProblem.disconnected);
      await t.to.discard(draft);
    } catch (e) {
      if (problemOf(e) != FileProblem.notFound) {
        t.leftover = draft.path;
        return;
      }
    }
    _undeleted.remove(address);
  }

  void _checkStopped(Transfer t) {
    if (t._stop.asked) throw const _Stopped();
  }

  Future<List<_Job>?> _plan(Transfer t) async {
    final to = t.to;
    final name = to.safeName(t.entry.name);
    var target = to.join(t.folder, name);
    if (t.entry.isSpecial) throw const FileProblemException(FileProblem.notRegular);
    if (!t.entry.isDirectory) {
      return t._jobs = [_Job(t.entry, target, mayExist: true)];
    }

    final found = await _FolderWalk(t).below(t.entry.path, '');
    final folders = found.folders, files = found.files;
    t.leftOut = found.leftOut;
    _checkStopped(t);

    var exists = t._made != null;
    target = t._made ?? target;
    final existing = exists ? null : await to.info(target);
    if (existing != null) {
      final answer = await _ask(
        t,
        Conflict._(
          name: name,
          isFolder: true,
          canReplace: existing.isDirectory,
          isOneOfSeveral: t._batch.size > 1,
          incoming: t.entry,
          existing: existing,
        ),
      );
      switch (answer) {
        case ConflictAnswer.skip:
          return null;
        case ConflictAnswer.keepBoth:
          target = await _unused(to, t.folder, name, isDirectory: true);
        case ConflictAnswer.replace:
          exists = true;
      }
    }

    final places = <String, String>{'': target};
    final taken = <String>{};
    String place(String relative, {required bool isDirectory}) => places[relative] ??= () {
      final slash = relative.lastIndexOf('/');
      final parent = slash < 0 ? target : place(relative.substring(0, slash), isDirectory: true);
      final own = to.safeName(relative.substring(slash + 1));
      var path = to.join(parent, own);
      for (var i = 2; !taken.add(to.nameKey(path)); i++) {
        path = to.join(parent, numberedName(own, i, isDirectory: isDirectory));
      }
      return path;
    }();

    Future<void> create(String path, RemoteEntry source) async {
      final permissions = _permissionsFor(t, source);
      await to.createFolder(path, permissions: permissions);
      if (permissions != null) t._folderPermissions[path] = permissions;
    }

    if (!exists) await create(target, t.entry);
    t._made = target;
    final merged = <String>{if (exists) ''};
    for (final (folder, source) in folders) {
      _checkStopped(t);
      final path = place(folder, isDirectory: true);
      final slash = folder.lastIndexOf('/');
      final above = slash < 0 ? '' : folder.substring(0, slash);
      final there = merged.contains(above) ? await to.info(path) : null;
      if (there == null) {
        await create(path, source);
      } else if (there.isDirectory) {
        merged.add(folder);
      } else {
        throw const FileProblemException(FileProblem.fileInTheWay);
      }
    }
    t
      ..result = target
      ..files = files.length
      ..total = files.fold<int>(0, (sum, file) => sum + (file.$2.size ?? 0));
    return t._jobs = [
      for (final (relative, entry) in files)
        _Job(
          entry,
          place(relative, isDirectory: false),
          mayExist: merged.contains(relative.contains('/') ? relative.substring(0, relative.lastIndexOf('/')) : ''),
        ),
    ];
  }

  static int? _permissionsFor(Transfer t, RemoteEntry source) => t.from.isLocal || t.to.isLocal
      ? null
      : switch (source.permissions) {
          final mode? => mode & 0x1ff,
          null => null,
        };

  Future<void> _setFolderPermissions(Transfer t) async {
    for (final MapEntry(key: folder, value: permissions) in t._folderPermissions.entries.toList().reversed) {
      _checkStopped(t);
      await t.to.setFolderPermissions(folder, permissions);
      t._folderPermissions.remove(folder);
    }
  }

  Future<String> _unused(FileStore store, String folder, String name, {bool isDirectory = false}) async {
    for (var i = 2; ; i++) {
      final path = store.join(folder, numberedName(name, i, isDirectory: isDirectory));
      if (await store.info(path) == null) return path;
    }
  }

  Future<ConflictAnswer> _ask(Transfer t, Conflict conflict, {bool changedMeanwhile = false}) {
    final stop = t._stop;
    return _unlessStopped(
      stop,
      t._batch.questions.run(() async {
        final known = t._batch.known(conflict);
        if (known != null && !(changedMeanwhile && known == ConflictAnswer.replace)) return known;
        if (stop.asked) throw const _Stopped();
        t.question = conflict;
        _tell();
        try {
          final (answer, forRest) = await _unlessStopped(stop, conflict._answer.future);
          if (forRest) t._batch.remember(conflict, answer);
          return answer;
        } finally {
          t.question = null;
          _tell();
        }
      }),
    );
  }

  static Future<T> _unlessStopped<T>(StopSignal stop, Future<T> work) async {
    final stopped = Completer<T>();
    void halt() => stopped.completeError(const _Stopped());
    stop.onAsked(halt);
    try {
      return await Future.any([work, stopped.future]);
    } finally {
      stop.forget(halt);
    }
  }

  static bool _endsAll(FileProblem problem) =>
      problem == FileProblem.disconnected || problem == FileProblem.noSpace || problem == FileProblem.folderAccessLost;

  Future<void> _work(Transfer t, List<_Job> waiting) async {
    while (waiting.isNotEmpty && !t._stop.asked) {
      final job = waiting.removeAt(0);
      try {
        await _copyFile(t, job);
      } on _Stopped {
        return;
      } catch (e) {
        final problem = problemOf(e);
        if (t._stop.asked) return;
        if (_endsAll(problem)) {
          t._stop.ask();
          rethrow;
        }
        job.problem = problem;
      }
    }
  }

  Future<T?> _unlessTaken<T>(Transfer t, _Job job, Future<T> Function() work) async {
    while (true) {
      try {
        return await work();
      } on FileProblemException catch (e) {
        if (e.problem != FileProblem.exists && e.problem != FileProblem.changed) rethrow;
      }
      if (!await _settle(t, job, changedMeanwhile: true)) return null;
      job.draft = job.draft?.goingTo(job.target, replaces: job.existing);
    }
  }

  Future<T> _alone<T>(Transfer t, String target, Future<T> Function() work) async {
    final place = (t.to.isLocal ? null : t.to.connection, target.toLowerCase());
    for (var other = _taken[place]; other != null; other = _taken[place]) {
      await _unlessStopped(t._stop, other);
    }
    final ended = Completer<void>();
    _taken[place] = ended.future;
    try {
      return await work();
    } finally {
      _taken.remove(place);
      ended.complete();
    }
  }

  Future<bool> _settle(Transfer t, _Job job, {bool changedMeanwhile = false}) async {
    final to = t.to;
    job.existing = null;
    final existing = await to.info(job.target);
    if (existing != null) {
      final name = to.safeName(job.source.name);
      final answer = await _ask(
        t,
        Conflict._(
          name: name,
          isFolder: false,
          canReplace: !existing.isDirectory && !existing.isSpecial,
          isOneOfSeveral: t._batch.size > 1 || t.files > 1,
          incoming: job.source,
          existing: existing,
        ),
        changedMeanwhile: changedMeanwhile,
      );
      switch (answer) {
        case ConflictAnswer.skip:
          job
            ..done = true
            ..skipped = true;
          t.total = (t.total ?? 0) - (job.source.size ?? 0);
          return false;
        case ConflictAnswer.keepBoth:
          job.target = await _unused(to, to.parent(job.target), name);
        case ConflictAnswer.replace:
          job.existing = existing;
      }
    }
    return true;
  }

  Future<void> _copyFile(Transfer t, _Job job) async {
    final from = t.from, to = t.to;
    if (!job.settled) {
      if (job.mayExist && !await _settle(t, job)) return;
      job.settled = true;
    }
    _checkStopped(t);

    Future<String> commit() => to.commit(job.draft!, job.offset);
    String? result;
    if (job.draft case final draft? when !draft.inPlace) {
      final now = await from.info(job.source.path);
      if (now == null) throw const FileProblemException(FileProblem.notFound);
      _checkStopped(t);
      final same = now.size == job.source.size && now.modified == job.source.modified;
      final left = await to.leftOf(draft);
      if (left == null) {
        await _discard(t, job);
        return _copyFile(t, job);
      }
      final arrived = same ? left.size ?? 0 : 0;
      final sure = min(arrived, job.offset) - to.unsureTail;
      job
        ..source = now
        ..offset = max(sure, 0);
    } else {
      job.offset = 0;
      final started = await _unlessTaken(
        t,
        job,
        () => _alone(t, job.target, () async {
          final draft = job.draft = await to.draft(
            job.target,
            replaces: job.existing,
            permissions: _permissionsFor(t, job.source),
          );
          if (draft.inPlace) {
            await _writeWhole(t, job, draft);
            result = await commit();
          }
          return draft;
        }),
      );
      if (started == null) return;
    }
    if (result == null) {
      await _writeWhole(t, job, job.draft!);
      result = await _unlessTaken(t, job, () => _alone(t, job.draft!.target, commit));
    }
    if (result == null) return _discard(t, job);
    job.done = true;
    if (job.halfWritten == result) job.halfWritten = null;
    if (!t.entry.isDirectory) t.result = result;
    _progress(t);
  }

  Future<void> _writeWhole(Transfer t, _Job job, Draft draft) async {
    await _write(t, job, draft);
    while (!await _isWhole(t, job, draft)) {
      final again = job.repeated;
      job
        ..repeated = !again
        ..offset = 0;
      if (again) throw const FileProblemException(FileProblem.changedMeanwhile);
      await _write(t, job, draft);
    }
    _checkStopped(t);
  }

  Future<void> _write(Transfer t, _Job job, Draft draft) async {
    _checkStopped(t);
    final start = job.offset;
    if (draft.inPlace) job.halfWritten = draft.target;
    await t.to.write(
      draft,
      t.from.read(job.source.path, offset: start),
      offset: start,
      onProgress: (written) {
        job.offset = start + written;
        _progress(t);
      },
      stop: t._stop,
    );
    _checkStopped(t);
  }

  Future<bool> _isWhole(Transfer t, _Job job, Draft draft) async {
    final before = job.source;
    final now = await t.from.info(before.path);
    final expected = before.size ?? 0;
    if (now == null) return job.offset >= expected;
    final size = now.size ?? 0;
    if (size == expected && (now.modified == before.modified || size == 0)) {
      if (job.offset < size) throw const FileProblemException(FileProblem.failed);
      return true;
    }
    final onlyGrew = size > expected && job.offset >= expected && await _startsWithCopy(t, job, draft);
    _checkStopped(t);
    job.source = now;
    return onlyGrew;
  }

  Future<bool> _startsWithCopy(Transfer t, _Job job, Draft draft) async {
    _checkStopped(t);
    final int? copy;
    try {
      copy = await _checksum(t.to.read(draft.path), job.offset, t._stop);
    } catch (e) {
      final folderIsWriteOnly = problemOf(e) == FileProblem.denied;
      if (folderIsWriteOnly) return true;
      rethrow;
    }
    _checkStopped(t);
    return copy != null && copy == await _checksum(t.from.read(job.source.path), job.offset, t._stop);
  }

  static Future<int?> _checksum(Stream<Uint8List> data, int length, StopSignal stop) async {
    var sum = 0, left = length;
    await for (final chunk in data) {
      final part = chunk.length <= left ? chunk : Uint8List.sublistView(chunk, 0, left);
      sum = getCrc32(part, sum);
      left -= part.length;
      if (left == 0 || stop.asked) break;
    }
    return left == 0 ? sum : null;
  }

  void _progress(Transfer t) {
    t._measure();
    final now = Transfer._clock.elapsedMilliseconds;
    if (now - _lastTold >= 100) _tell();
  }

  void _tell() {
    _lastTold = Transfer._clock.elapsedMilliseconds;
    notifyListeners();
  }
}
