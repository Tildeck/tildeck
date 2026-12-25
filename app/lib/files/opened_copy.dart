import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../ssh/file_browser.dart';
import 'file_store.dart';
import 'transfers.dart';

enum CopyState { opening, watching, uploading, uploaded, changedOnServer, failed }

class OpenedCopy extends ChangeNotifier {
  OpenedCopy._(this._browser, this.version, this.file);

  final FileBrowser _browser;
  final FileVersion version;
  final File file;
  CopyState state = CopyState.opening;
  int arrived = 0;
  FileProblem? problem;
  DateTime? uploadedAt;

  (DateTime, int)? _seen;
  final _stop = StopSignal();
  Timer? _timer;
  bool _checking = false;
  bool _closed = false;

  String get name => version.name;

  static Directory _folder(Directory temporary) =>
      Directory('${temporary.path}${Platform.pathSeparator}tildeck-open-files');

  static Future<OpenedCopy?> open(FileBrowser browser, RemoteEntry entry, Directory temporary) async {
    final store = browser.store;
    final now = await store.info(entry.path);
    if (now == null) throw FileProblemException(missing(entry.path));
    if (now.isSpecial) throw const FileProblemException(FileProblem.notRegular);
    final folder = await (await _folder(temporary).create(recursive: true)).createTemp('file-');
    final local = LocalStore.instance;
    final path = local.join(folder.path, local.safeName(entry.name));
    final copy = OpenedCopy._(browser, FileVersion.of(now), File(path));
    browser.opened.add(copy);
    browser.openedChanged();
    try {
      await local.write(
        Draft(path, path),
        store.read(entry.path),
        offset: 0,
        onProgress: copy._arrive,
        stop: copy._stop,
      );
      if (!copy._closed) {
        copy
          .._seen = await _stamp(copy.file)
          .._become(CopyState.watching);
        return copy;
      }
    } catch (_) {
      await copy._forget();
      if (copy._closed) return null;
      rethrow;
    }
    await copy._forget();
    return null;
  }

  Future<void> _forget() async {
    _browser.opened.remove(this);
    _browser.openedChanged();
    await _remove(file.parent);
  }

  final _sinceTold = Stopwatch()..start();

  void _arrive(int bytes) {
    arrived = bytes;
    if (_closed || _sinceTold.elapsedMilliseconds < 100) return;
    _sinceTold.reset();
    notifyListeners();
  }

  static Future<(DateTime, int)> _stamp(File file) async {
    final stat = await file.stat();
    return (stat.modified, stat.type == FileSystemEntityType.notFound ? -1 : stat.size);
  }

  void watch({Duration every = const Duration(seconds: 1)}) {
    _timer ??= Timer.periodic(every, (_) => check());
  }

  Future<void> check() async {
    if (_checking || _closed || state == CopyState.uploading || state == CopyState.changedOnServer) return;
    _checking = true;
    try {
      final now = await _stamp(file);
      if (now.$2 < 0 || now == _seen) return;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (await _stamp(file) != now) return;
      _seen = now;
      await upload();
    } finally {
      _checking = false;
    }
  }

  Future<void> upload({bool approved = false}) async {
    if (approved) version.approveFound();
    _become(CopyState.uploading);
    try {
      await _browser.replaceContents(version, () => LocalStore.instance.read(file.path));
      uploadedAt = DateTime.now();
      _become(CopyState.uploaded);
    } catch (e) {
      problem = problemOf(e);
      _become(problem == FileProblem.changed ? CopyState.changedOnServer : CopyState.failed);
    }
  }

  void _become(CopyState next) {
    state = next;
    if (next != CopyState.failed && next != CopyState.changedOnServer) problem = null;
    if (!_closed) notifyListeners();
  }

  bool get unsaved => state == CopyState.failed || state == CopyState.changedOnServer || state == CopyState.uploading;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (state == CopyState.opening) return _stop.ask();
    _timer?.cancel();
    _browser.opened.remove(this);
    _browser.store.hold();
    try {
      while (state == CopyState.uploading) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final now = await _stamp(file);
      if (now.$2 >= 0 && now != _seen) await upload();
    } finally {
      _browser.store.release();
    }
    if (unsaved) {
      _handOver();
    } else {
      await _remove(file.parent);
    }
  }

  void _handOver() => TransferCenter.instance.copy(
    [LocalStore.entryOf(file.path, file.statSync())],
    from: LocalStore.instance,
    to: _browser.store,
    folder: parentOf(version.path),
  );

  static Future<void> _remove(Directory folder) async {
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }

  static const _keptFor = Duration(days: 7);

  static Future<void> cleanUp(Directory temporary) async {
    final folder = _folder(temporary);
    if (!await folder.exists()) return;
    await for (final copy in folder.list().where((item) => item is Directory).cast<Directory>()) {
      final stat = await copy.stat();
      if (DateTime.now().difference(stat.modified) > _keptFor) await _remove(copy);
    }
  }
}
