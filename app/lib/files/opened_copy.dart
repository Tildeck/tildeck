import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../ssh/file_browser.dart';
import 'file_store.dart';
import 'transfers.dart';

enum CopyState { watching, uploading, uploaded, changedOnServer, failed }

class OpenedCopy extends ChangeNotifier {
  OpenedCopy._(this._browser, this.version, this.file, this._seen);

  final FileBrowser _browser;
  final FileVersion version;
  final File file;
  CopyState state = CopyState.watching;
  FileProblem? problem;
  DateTime? uploadedAt;

  (DateTime, int) _seen;
  Timer? _timer;
  bool _checking = false;
  bool _closed = false;

  String get name => version.name;

  static Directory _folder(Directory temporary) =>
      Directory('${temporary.path}${Platform.pathSeparator}tildeck-open-files');

  static Future<OpenedCopy> open(FileBrowser browser, RemoteEntry entry, Directory temporary) async {
    final store = browser.store;
    final now = await store.info(entry.path);
    if (now == null) throw const FileProblemException(FileProblem.notFound);
    final folder = await (await _folder(temporary).create(recursive: true)).createTemp('file-');
    final local = LocalStore.instance;
    final path = local.join(folder.path, local.safeName(entry.name));
    try {
      await local.write(Draft(path, path), store.read(entry.path), offset: 0, onProgress: (_) {}, stop: StopSignal());
    } catch (_) {
      await _remove(folder);
      rethrow;
    }
    final file = File(path);
    final copy = OpenedCopy._(browser, FileVersion.of(now), file, await _stamp(file));
    browser.opened.add(copy);
    return copy;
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

  Future<void> upload({bool overwrite = false}) async {
    _become(CopyState.uploading);
    try {
      await _browser.replaceContents(version, () => LocalStore.instance.read(file.path), overwrite: overwrite);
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
