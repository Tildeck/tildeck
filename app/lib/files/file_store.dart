import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../local/local_names.dart';
import '../local/windows_hidden.dart';
import '../ssh/reconnection.dart';
import 'entry.dart';

class StopSignal {
  bool _asked = false;
  final _listeners = <void Function()>[];

  bool get asked => _asked;

  void ask() {
    if (_asked) return;
    _asked = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
  }

  void onAsked(void Function() listener) => _asked ? listener() : _listeners.add(listener);
  void forget(void Function() listener) => _listeners.remove(listener);
}

class Draft {
  const Draft(this.path, this.target, {this.inPlace = false, this.permissions, this.replaces, this.hasRightsOf});

  final String path;
  final String target;
  final bool inPlace;

  final int? permissions;
  final RemoteEntry? replaces;
  final RemoteEntry? hasRightsOf;

  Draft goingTo(String other, {RemoteEntry? replaces}) =>
      Draft(path, other, inPlace: inPlace, permissions: permissions, replaces: replaces);

  void mustNotCost(RemoteEntry? there) {
    if (there == null || there.isStill(replaces)) return;
    throw FileProblemException(replaces == null ? FileProblem.exists : FileProblem.changed);
  }
}

final _random = Random.secure();

String randomHex(int length) => List.generate(length, (_) => _random.nextInt(16).toRadixString(16)).join();

String draftName() => '.tildeck-${randomHex(12)}.part';

bool isDraft(String path) => _draft.hasMatch(path);

final _draft = RegExp(r'(^|[/\\])\.?tildeck-[0-9a-f]{12}\.part$');

abstract class FileStore {
  bool get isLocal;

  final watchers = <void Function(String folder)>{};

  void changed(String folder) {
    for (final watcher in watchers.toList()) {
      watcher(folder);
    }
  }

  void hold() {}
  void release() {}

  bool get connected => true;

  final onConnection = <void Function(FileStore store)>{};
  Reconnection? get reconnection => null;
  bool get reconnecting => false;
  bool get cutOff => false;

  Object get connection => this;

  String join(String folder, String name);
  String parent(String path);

  String safeName(String name);

  int get unsureTail => 0;

  String nameKey(String name) => name;

  String? addressHere(String path) => null;

  final undeleted = <String>{};

  Future<String> home();
  Future<List<RemoteEntry>> list(String folder);

  Future<RemoteEntry?> info(String path);

  Future<String> realPath(String path) async => path;

  Future<void> createFolder(String path, {int? permissions});

  Future<void> setFolderPermissions(String path, int permissions) async {}
  Future<void> rename(String from, String to);
  Future<void> removeFile(String path);
  Future<void> removeFolder(String path);

  Stream<Uint8List> read(String path, {int offset = 0});

  Future<void> write(
    Draft draft,
    Stream<Uint8List> data, {
    required int offset,
    required void Function(int written) onProgress,
    required StopSignal stop,
  });

  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions});

  Future<RemoteEntry?> leftOf(Draft draft) => info(draft.path);

  Future<String> commit(Draft draft, int length);

  Future<void> discard(Draft draft);
}

Future<void> pump(Stream<Uint8List> data, Future<void> Function(Uint8List chunk) write, StopSignal stop) {
  if (stop.asked) return Future.value();
  final done = Completer<void>();
  var writing = Future<void>.value();
  late final StreamSubscription<Uint8List> reading;
  void finish([Object? error]) {
    if (done.isCompleted) return;
    error == null ? done.complete() : done.completeError(error);
  }

  void halt() {
    reading.cancel().ignore();
    writing.then((_) => finish(), onError: finish);
  }

  reading = data.listen(
    (chunk) {
      reading.pause();
      writing = write(chunk);
      writing.then(
        (_) => reading.resume(),
        onError: (Object e) {
          reading.cancel().ignore();
          finish(e);
        },
      );
    },
    onDone: finish,
    onError: finish,
    cancelOnError: true,
  );
  stop.onAsked(halt);
  return done.future.whenComplete(() => stop.forget(halt));
}

class LocalStore extends FileStore {
  LocalStore();

  static final LocalStore instance = LocalStore();

  @override
  bool get isLocal => true;

  @override
  String join(String folder, String name) =>
      folder.endsWith(Platform.pathSeparator) || (Platform.isWindows && folder.endsWith('/'))
      ? '$folder$name'
      : '$folder${Platform.pathSeparator}$name';

  @override
  String parent(String path) => localParentOf(path);

  @override
  String safeName(String name) => localNameFor(name);

  @override
  String? addressHere(String path) => path;

  @override
  String nameKey(String name) => Platform.isWindows || Platform.isMacOS ? name.toLowerCase() : name;

  static Future<T> _try<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e) {
      throw asFileProblem(e);
    }
  }

  static RemoteEntry entryOf(String path, FileStat stat, {bool isLink = false, bool isHidden = false}) => RemoteEntry(
    name: localNameOf(path),
    path: path,
    isDirectory: stat.type == FileSystemEntityType.directory,
    isLink: isLink,
    markedHidden: isHidden,
    isSpecial: switch (stat.type) {
      FileSystemEntityType.file || FileSystemEntityType.directory => false,
      FileSystemEntityType.notFound => !isLink,
      _ => true,
    },
    size: stat.type == FileSystemEntityType.file ? stat.size : null,
    modified: stat.type == FileSystemEntityType.notFound ? null : stat.modified,
    permissions: Platform.isWindows ? null : stat.mode & 0xfff,
  );

  @override
  Future<String> home() async =>
      Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? Directory.current.path;

  @override
  Future<List<RemoteEntry>> list(String folder) => _try(() async {
    final hidden = Platform.isWindows ? hiddenNamesIn(folder) : Future.value(const <String>{});
    final items = await Directory(folder).list(followLinks: false).toList();
    final hiddenNames = await hidden;
    return Future.wait([
      for (final item in items)
        () async {
          return entryOf(
            item.path,
            await FileStat.stat(item.path),
            isLink: item is Link,
            isHidden: hiddenNames.contains(localNameOf(item.path)),
          );
        }(),
    ]);
  });

  @override
  Future<RemoteEntry?> info(String path) => _try(() async {
    return _entryIfThere(path, await FileStat.stat(path), isLink: await FileSystemEntity.isLink(path));
  });

  static RemoteEntry? _entryIfThere(String path, FileStat stat, {required bool isLink}) =>
      stat.type == FileSystemEntityType.notFound && !isLink ? null : entryOf(path, stat, isLink: isLink);

  @override
  Future<String> realPath(String path) => _try(() => Directory(path).resolveSymbolicLinks());

  @override
  Future<void> createFolder(String path, {int? permissions}) => _try(() => Directory(path).create());

  @override
  Future<void> rename(String from, String to) => _try(() async {
    if (await FileSystemEntity.isDirectory(from) && !await FileSystemEntity.isLink(from)) {
      await Directory(from).rename(to);
    } else {
      await File(from).rename(to);
    }
  });

  @override
  Future<void> removeFile(String path) => _try(() async {
    if (await FileSystemEntity.isLink(path)) {
      await Link(path).delete();
    } else {
      await File(path).delete();
    }
  });

  @override
  Future<void> removeFolder(String path) => _try(() => Directory(path).delete());

  @override
  Stream<Uint8List> read(String path, {int offset = 0}) => File(path)
      .openRead(offset)
      .map((chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk))
      .handleError((Object e) => throw asFileProblem(e));

  @override
  Future<void> write(
    Draft draft,
    Stream<Uint8List> data, {
    required int offset,
    required void Function(int written) onProgress,
    required StopSignal stop,
  }) => _try(() async {
    final file = await File(draft.path).open(mode: offset == 0 ? FileMode.writeOnly : FileMode.writeOnlyAppend);
    var written = 0;
    try {
      if (offset > 0) await file.truncate(offset);
      await pump(data, (chunk) async {
        await file.writeFrom(chunk);
        onProgress(written += chunk.length);
      }, stop);
    } finally {
      await file.close();
    }
  });

  @override
  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions}) =>
      _try(() async => Draft(join(parent(target), draftName()), target, replaces: replaces));

  @override
  Future<String> commit(Draft draft, int length) => _try(() async {
    if (length == 0 && !await File(draft.path).exists()) await File(draft.path).create();
    final target = draft.target;
    draft.mustNotCost(_entryIfThere(target, FileStat.statSync(target), isLink: FileSystemEntity.isLinkSync(target)));
    return File(draft.path).renameSync(draft.target).path;
  });

  @override
  Future<void> discard(Draft draft) => _try(() async {
    final file = File(draft.path);
    if (await file.exists()) await file.delete();
  });
}
