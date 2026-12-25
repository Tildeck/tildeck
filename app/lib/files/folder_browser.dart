import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ssh/ssh_connector.dart' show ConnectException, ConnectProblem;
import 'entry.dart';
import 'file_store.dart';
import 'folder_view.dart';

export 'folder_view.dart';

class Deletion {
  Deletion._();

  int found = 0;
  int done = 0;
  bool _stopped = false;

  void stop() => _stopped = true;
}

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

  FolderView view = const FolderView();
  bool get showHidden => view.showHidden;
  SortBy get sortBy => view.sortBy;
  bool get reversed => view.reversed;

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
    _relistAgain = true;
    if (!_relisting) unawaited(_relist());
  }

  Future<void> _relist() async {
    _relisting = true;
    while (_relistAgain && !_disposed && store.connected) {
      _relistAgain = false;
      final listing = Stopwatch()..start();
      try {
        await _list();
      } catch (_) {
        break;
      }
      changed();
      final rest = listing.elapsed * 5;
      if (_relistAgain && rest.inMilliseconds > 100) await Future<void>.delayed(rest);
    }
    _relisting = false;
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

  void show(FolderView next) {
    view = next;
    _show(_all);
    changed();
  }

  void setShowHidden(bool value) => show(FolderView(showHidden: value, sortBy: sortBy, reversed: reversed));

  void setSortBy(SortBy value) =>
      show(FolderView(showHidden: showHidden, sortBy: value, reversed: sortBy == value && !reversed));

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

  Deletion? deleting;

  static const _removalsAtOnce = 16;

  Future<void> deleteAll(List<RemoteEntry> list) => guard(() async {
    final deletion = deleting = Deletion._();
    try {
      final problem = await _removeAll(list, deletion);
      if (problem != null) throw problem;
    } finally {
      deleting = null;
      if (store.connected) await _list();
    }
  });

  Future<Object?> _removeAll(List<RemoteEntry> list, Deletion deletion) async {
    Object? first;
    Future<void> each<T>(List<T> items, Future<void> Function(T item) act) async {
      final waiting = items.iterator;
      Future<void> lane() async {
        while (!deletion._stopped && waiting.moveNext()) {
          try {
            await act(waiting.current);
          } catch (e) {
            first ??= e;
            if (problemOf(e) == FileProblem.disconnected) deletion.stop();
          }
          _tellSometimes();
        }
      }

      await Future.wait([for (var i = 0; i < _removalsAtOnce; i++) lane()]);
    }

    final files = <RemoteEntry>[];
    final levels = <List<RemoteEntry>>[];
    void sort(List<RemoteEntry> found, List<RemoteEntry> folders) {
      for (final entry in found) {
        (entry.isDirectory && !entry.isLink ? folders : files).add(entry);
      }
      deletion.found += found.length;
    }

    var level = <RemoteEntry>[];
    sort(list, level);
    while (level.isNotEmpty) {
      levels.add(level);
      final below = <RemoteEntry>[];
      await each(level, (folder) async => sort(await store.list(folder.path), below));
      level = below;
    }
    await each(files, (file) async {
      await store.removeFile(file.path);
      deletion.done++;
    });
    for (final folders in levels.reversed) {
      await each(folders, (folder) async {
        await store.removeFolder(folder.path);
        deletion.done++;
      });
    }
    return first;
  }

  final _sinceTold = Stopwatch()..start();

  void _tellSometimes() {
    if (_sinceTold.elapsedMilliseconds < 100) return;
    _sinceTold.reset();
    changed();
  }

  Future<void> delete(RemoteEntry entry) => deleteAll([entry]);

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
