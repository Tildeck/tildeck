import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'entry.dart';
import 'file_store.dart';

class DocumentStore extends FileStore {
  DocumentStore._(this._uris);

  static const _channel = MethodChannel('tildeck/documents');
  static const _piece = 256 * 1024;

  final Map<String, String> _uris;

  @override
  bool get isLocal => true;

  static Future<T?> _call<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      throw FileProblemException(switch (e.code) {
        'missing' => FileProblem.notFound,
        'access' => FileProblem.folderAccessLost,
        'space' => FileProblem.noSpace,
        _ => FileProblem.localDenied,
      });
    }
  }

  static RemoteEntry _entry(String path, Map<Object?, Object?> document) => RemoteEntry(
    name: document['name']! as String,
    path: path,
    isDirectory: document['folder'] == true,
    isLink: false,
    size: document['size'] as int?,
    modified: switch (document['modified']) {
      final int at => DateTime.fromMillisecondsSinceEpoch(at),
      _ => null,
    },
  );

  static Future<(DocumentStore, List<RemoteEntry>)?> pickFiles() async {
    final picked = await _call<List<Object?>>('pickFiles');
    if (picked == null || picked.isEmpty) return null;
    final uris = <String, String>{};
    final entries = <RemoteEntry>[];
    for (final (i, item) in picked.indexed) {
      final document = item! as Map<Object?, Object?>;
      final path = '/$i/${document['name']}';
      uris[path] = document['uri']! as String;
      entries.add(_entry(path, document));
    }
    return (DocumentStore._(uris), entries);
  }

  static Future<(DocumentStore, RemoteEntry)?> pickFolder() async {
    final document = await _call<Map<Object?, Object?>>('pickFolder', {'keep': false});
    if (document == null) return null;
    final path = '/${document['name']}';
    return (DocumentStore._({path: document['uri']! as String}), _entry(path, document));
  }

  static Future<({String uri, String name})?> chooseDownloadFolder() async {
    final document = await _call<Map<Object?, Object?>>('pickFolder', {'keep': true});
    return document == null ? null : (uri: document['uri']! as String, name: document['name']! as String);
  }

  static Future<bool> canUse(String uri) async => await _call<bool>('canUse', {'uri': uri}) ?? false;

  static DocumentStore folder(String uri) => DocumentStore._({'/': uri});

  Future<bool> view(String path) async => await _call<bool>('view', {'uri': await _uri(path)}) ?? false;

  Future<bool> share(String path) async => await _call<bool>('share', {'uri': await _uri(path)}) ?? false;

  Future<String> _uri(String path) async =>
      await _find(path) ?? (throw const FileProblemException(FileProblem.notFound));

  Future<String?> _find(String path) async {
    final known = _uris[path];
    if (known != null) return known;
    if (path == '/') return null;
    final folder = await _find(parentOf(path));
    if (folder == null) return null;
    await _children(parentOf(path), folder);
    return _uris[path];
  }

  Future<List<RemoteEntry>> _children(String folder, String uri) async {
    final found = await _call<List<Object?>>('list', {'uri': uri}) ?? const [];
    return [
      for (final item in found)
        () {
          final document = item! as Map<Object?, Object?>;
          final path = joinRemote(folder, document['name']! as String);
          _uris[path] = document['uri']! as String;
          return _entry(path, document);
        }(),
    ];
  }

  @override
  String join(String folder, String name) => joinRemote(folder, name);

  @override
  String parent(String path) => parentOf(path);

  @override
  String safeName(String name) => switch (name) {
    '' || '.' || '..' => '_',
    _ => name.replaceAll(RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*]'), '_'),
  };

  @override
  String nameKey(String name) => name.toLowerCase();

  @override
  Future<String> home() async => '/';

  @override
  Future<List<RemoteEntry>> list(String folder) async => _children(folder, await _uri(folder));

  @override
  Future<RemoteEntry?> info(String path) async {
    final uri = await _find(path);
    if (uri == null) return null;
    final document = await _call<Map<Object?, Object?>>('info', {'uri': uri});
    if (document == null) _uris.remove(path);
    return document == null ? null : _entry(path, document);
  }

  @override
  Future<void> createFolder(String path) async {
    _uris[path] = (await _call<String>('create', {
      'folder': await _uri(parentOf(path)),
      'name': path.substring(path.lastIndexOf('/') + 1),
      'isFolder': true,
    }))!;
  }

  @override
  Future<void> rename(String from, String to) async {
    _uris[to] = (await _call<String>('rename', {
      'uri': await _uri(from),
      'name': to.substring(to.lastIndexOf('/') + 1),
    }))!;
    _uris.remove(from);
  }

  @override
  Future<void> removeFile(String path) async {
    await _call<void>('delete', {'uri': await _uri(path)});
    _uris.remove(path);
  }

  @override
  Future<void> removeFolder(String path) => removeFile(path);

  @override
  Stream<Uint8List> read(String path, {int offset = 0}) async* {
    final id = await _call<int>('openRead', {'uri': await _uri(path), 'offset': offset});
    try {
      while (true) {
        final piece = await _call<Uint8List>('read', {'id': id, 'max': _piece});
        if (piece == null || piece.isEmpty) break;
        yield piece;
      }
    } finally {
      await _call<void>('close', {'id': id});
    }
  }

  @override
  Future<void> write(
    Draft draft,
    Stream<Uint8List> data, {
    required int offset,
    required void Function(int written) onProgress,
    required StopSignal stop,
  }) async {
    final id = await _call<int>('openWrite', {'uri': await _uri(draft.path), 'offset': offset});
    final gathered = BytesBuilder(copy: false);
    var written = 0;
    Future<void> send() async {
      if (gathered.isEmpty) return;
      final piece = gathered.takeBytes();
      await _call<void>('write', {'id': id, 'bytes': piece});
      onProgress(written += piece.length);
    }

    try {
      await pump(data, (chunk) async {
        gathered.add(chunk);
        if (gathered.length >= _piece) await send();
      }, stop);
      if (!stop.asked) await send();
    } finally {
      await _call<void>('close', {'id': id});
    }
  }

  @override
  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions}) async {
    final folder = parentOf(target);
    final name = draftName().substring(1);
    final path = joinRemote(folder, name);
    _uris[path] = (await _call<String>('create', {'folder': await _uri(folder), 'name': name, 'isFolder': false}))!;
    return Draft(path, target);
  }

  @override
  Future<String> commit(Draft draft, int length, {bool replace = false}) async {
    if (await _find(draft.target) != null) {
      if (!replace) throw const FileProblemException(FileProblem.exists);
      await removeFile(draft.target);
    }
    await rename(draft.path, draft.target);
    return draft.target;
  }

  @override
  Future<void> discard(Draft draft) async {
    if (_uris.containsKey(draft.path)) await removeFile(draft.path);
  }
}
