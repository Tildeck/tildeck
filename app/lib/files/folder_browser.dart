import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ssh/ssh_connector.dart' show ConnectException, ConnectProblem;
import 'entry.dart';
import 'file_store.dart';

enum SortBy { name, size, modified, kind }

abstract class FolderBrowser extends ChangeNotifier {
  FolderBrowser() {
    store.watchers.add(_folderChanged);
  }

  FileStore get store;

  String? path;
  List<RemoteEntry> _all = const [];
  List<RemoteEntry>? _shown;

  List<RemoteEntry> get entries => _shown ??= [
    for (final entry in _all)
      if ((showHidden || !entry.isHidden) &&
          (filter.isEmpty || entry.name.toLowerCase().contains(filter.toLowerCase())))
        entry,
  ];

  @protected
  set entries(List<RemoteEntry> list) => _show(list);

  void _show(List<RemoteEntry> list) {
    _all = _sorted(list);
    _shown = null;
  }

  bool showHidden = false;
  SortBy sortBy = SortBy.name;
  bool reversed = false;

  String filter = '';
  bool loading = false;
  FileProblem? problem;
  ConnectProblem? connectProblem;

  final recent = <String>[];
  static const _maxRecent = 12;

  bool _disposed = false;
  bool get disposed => _disposed;
  int _asked = 0;

  bool get atRoot => path == null || store.parent(path!) == path;

  Future<void> start() => openWhere(() => store.home());

  Future<void> open(String folder) => openWhere(() async => folder);

  Future<void> up() => atRoot ? Future.value() : open(store.parent(path!));

  Future<void> refresh() => path == null ? start() : open(path!);

  Future<void> goTo(String typed);

  @protected
  Future<void> openWhere(Future<String> Function() folder) {
    final asked = ++_asked;
    return guard(() async {
      final target = await folder();
      final list = await store.list(target);
      if (asked != _asked) return;
      if (target != path) filter = '';
      path = target;
      _show(list);
      recent
        ..remove(target)
        ..insert(0, target);
      if (recent.length > _maxRecent) recent.removeLast();
      await listed();
    });
  }

  @protected
  Future<void> listed() async {}

  bool _relisting = false;
  bool _relistAgain = false;

  void _folderChanged(String folder) {
    if (folder != path || _disposed) return;
    if (_relisting) {
      _relistAgain = true;
      return;
    }
    _relisting = true;
    unawaited(_relist());
  }

  Future<void> _relist() async {
    do {
      _relistAgain = false;
      final folder = path!;
      try {
        final list = await store.list(folder);
        if (folder == path) _show(list);
      } on FileProblemException {
        break;
      }
    } while (_relistAgain && !_disposed);
    _relisting = false;
    changed();
  }

  List<RemoteEntry> _sorted(List<RemoteEntry> list) {
    int byName(RemoteEntry a, RemoteEntry b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
    final sign = reversed ? -1 : 1;
    return [...list]..sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      final order = switch (sortBy) {
        SortBy.name => byName(a, b),
        SortBy.size => (b.size ?? 0).compareTo(a.size ?? 0),
        SortBy.modified => (b.modified ?? DateTime(0)).compareTo(a.modified ?? DateTime(0)),
        SortBy.kind => a.extension.compareTo(b.extension),
      };
      return order != 0 ? order * sign : byName(a, b);
    });
  }

  void setShowHidden(bool value) {
    showHidden = value;
    _shown = null;
    changed();
  }

  void setSortBy(SortBy value) {
    reversed = sortBy == value && !reversed;
    sortBy = value;
    _show(_all);
    changed();
  }

  void setFilter(String value) {
    if (value == filter) return;
    filter = value;
    _shown = null;
    changed();
  }

  String _typedName(String typed) {
    final name = typed.trim();
    if (name.isEmpty || store.safeName(name) != name) throw const FileProblemException(FileProblem.badName);
    return name;
  }

  Future<String> _freePath(String folder, String typed) async {
    final target = store.join(folder, _typedName(typed));
    if (await store.info(target) != null) throw const FileProblemException(FileProblem.exists);
    return target;
  }

  Future<void> _list() async {
    final folder = path!;
    final list = await store.list(folder);
    if (folder == path) _show(list);
  }

  Future<void> createFolder(String name) => guard(() async {
    await store.createFolder(await _freePath(path!, name));
    await _list();
  });

  Future<void> rename(RemoteEntry entry, String name) => guard(() async {
    final folder = store.parent(entry.path);
    final target = store.join(folder, _typedName(name));
    if (target == entry.path) return;
    if (store.nameKey(target) != store.nameKey(entry.path)) await _freePath(folder, name);
    await store.rename(entry.path, target);
    await _list();
  });

  Future<void> deleteAll(List<RemoteEntry> list) => guard(() async {
    try {
      for (final entry in list) {
        await _remove(entry);
      }
    } finally {
      if (store.connected) await _list();
    }
  });

  Future<void> delete(RemoteEntry entry) => deleteAll([entry]);

  Future<void> _remove(RemoteEntry entry) async {
    if (!entry.isDirectory || entry.isLink) return store.removeFile(entry.path);
    for (final inside in await store.list(entry.path)) {
      await _remove(inside);
    }
    await store.removeFolder(entry.path);
  }

  int _working = 0;

  @protected
  Future<void> guard(Future<void> Function() action) async {
    _working++;
    loading = true;
    problem = null;
    connectProblem = null;
    changed();
    try {
      await action();
    } on ConnectException catch (e) {
      connectProblem = e.problem;
      problem = FileProblem.disconnected;
    } catch (e) {
      problem = problemOf(e);
    } finally {
      loading = --_working > 0;
      changed();
    }
  }

  @protected
  void changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    store.watchers.remove(_folderChanged);
    super.dispose();
  }
}
