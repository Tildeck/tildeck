import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'entry.dart';
import 'file_store.dart';

typedef Chosen = ({FileStore store, List<RemoteEntry> entries});

typedef Shared = ({Chosen files, String? text});

bool sharingSupported = Platform.isAndroid;

class DocumentStore extends FileStore {
  DocumentStore._(this._uris);

  static const _channel = MethodChannel('tildeck/documents');
  static const _piece = 256 * 1024;

  final Map<String, String> _uris;
  final _listed = <String>{};
  final _listing = <String, Future<void>>{};
  bool? _renames;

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
    address: document['uri']! as String,
    isSpecial: document['foreign'] == true,
    size: document['size'] as int?,
    modified: switch (document['modified']) {
      final int at => DateTime.fromMillisecondsSinceEpoch(at),
      _ => null,
    },
  );

  static Future<(DocumentStore, List<RemoteEntry>)?> pickFiles() async {
    final picked = await _call<List<Object?>>('pickFiles');
    return picked == null || picked.isEmpty ? null : _chosen(picked);
  }

  static Future<({Chosen files, bool pictures})?> clipboard() async {
    final copied = await _call<Map<Object?, Object?>>('clipboard');
    if (copied == null) return null;
    final (store, entries) = _chosen(copied['files']! as List<Object?>);
    return (files: (store: store, entries: entries), pictures: copied['pictures'] == true);
  }

  static Future<List<Shared?>> takeShared() async => [
    for (final shared in await _call<List<Object?>>('takeShared') ?? const [])
      shared == null ? null : _shared(shared as Map<Object?, Object?>),
  ];

  static Shared _shared(Map<Object?, Object?> shared) {
    final (store, entries) = _chosen(shared['files']! as List<Object?>);
    return (files: (store: store, entries: entries), text: shared['text'] as String?);
  }

  static set onShared(VoidCallback? arrived) => _channel.setMethodCallHandler(
    arrived == null
        ? null
        : (call) async {
            if (call.method == 'shared') arrived();
          },
  );

  static (DocumentStore, List<RemoteEntry>) _chosen(List<Object?> picked) {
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

  static Future<void> delete(String uri) => _call<void>('delete', {'uri': uri});

  static Future<String?> nameOf(String uri) async =>
      (await _call<Map<Object?, Object?>>('info', {'uri': uri}))?['name'] as String?;

  @override
  String? addressHere(String path) => _uris[path];

  Future<String> _uri(String path) async =>
      await _find(path) ?? (throw const FileProblemException(FileProblem.notFound));

  Future<String?> _find(String path) async {
    final known = _uris[path];
    if (known != null) return known;
    if (path == '/') return null;
    final parent = parentOf(path);
    final folder = await _find(parent);
    if (folder == null || _listed.contains(parent)) return null;
    await (_listing[parent] ??= _listOnce(parent, folder));
    return _uris[path];
  }

  Future<void> _listOnce(String folder, String uri) async {
    try {
      await _children(folder, uri);
    } finally {
      _listing.remove(folder)?.ignore();
    }
  }

  Future<List<RemoteEntry>> _children(String folder, String uri) async {
    final found = await _call<List<Object?>>('list', {'uri': uri}) ?? const [];
    _listed.add(folder);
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
    if (document != null) return _entry(path, document);
    _uris.remove(path);
    return path != '/' && _uris.containsKey(parentOf(path)) ? _now(path) : null;
  }

  Future<RemoteEntry?> _now(String path) async {
    final document = await _call<Map<Object?, Object?>>('find', {
      'folder': await _uri(parentOf(path)),
      'name': path.substring(path.lastIndexOf('/') + 1),
      'known': _uris[path],
    });
    if (document == null) {
      _uris.remove(path);
      return null;
    }
    _uris[path] = document['uri']! as String;
    return _entry(path, document);
  }

  @override
  Future<void> createFolder(String path, {int? permissions}) async {
    await _create(path, isFolder: true);
    _listed.add(path);
  }

  Future<void> _create(String path, {required bool isFolder}) async {
    _uris[path] = (await _call<String>('create', {
      'folder': await _uri(parentOf(path)),
      'name': path.substring(path.lastIndexOf('/') + 1),
      'isFolder': isFolder,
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
  Future<void> removeFolder(String path) {
    _listed.remove(path);
    return removeFile(path);
  }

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
    final uri = await _uri(draft.path);
    final gathered = BytesBuilder(copy: false);
    var written = 0;
    int? id;
    Future<void> send() async {
      if (gathered.isEmpty) return;
      id ??= await _call<int>('openWrite', {'uri': uri, 'offset': offset});
      final piece = gathered.takeBytes();
      await _call<void>('write', {'id': id, 'bytes': piece});
      onProgress(written += piece.length);
    }

    try {
      await pump(data, (chunk) async {
        gathered.add(chunk);
        if (gathered.length >= _piece) await send();
      }, stop);
      if (stop.asked) return;
      if (id != null) return await send();
      final whole = gathered.takeBytes();
      await _call<void>('writeAll', {'uri': uri, 'offset': offset, 'bytes': whole});
      onProgress(whole.length);
    } finally {
      if (id != null) await _call<void>('close', {'id': id});
    }
  }

  @override
  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions}) async {
    final path = _beside(target);
    if (_renames ?? true) {
      await _create(path, isFolder: false);
      _renames ??= (await _call<Map<Object?, Object?>>('info', {'uri': _uris[path]}))?['renames'] != false;
      if (_renames!) return Draft(path, target, replaces: replaces);
      await _removeOrList(path);
    }
    if (replaces != null) {
      final now = await _now(target);
      if (now != null) {
        if (!now.isStill(replaces)) throw const FileProblemException(FileProblem.exists);
        return Draft(target, target, inPlace: true);
      }
    }
    await _create(target, isFolder: false);
    return Draft(target, target);
  }

  static String _beside(String target) => joinRemote(parentOf(target), draftName().substring(1));

  @override
  Future<String> commit(Draft draft, int length, {bool replace = false}) async {
    if (draft.path == draft.target) return draft.target;
    final mayHaveMoved = replace || _uris.containsKey(draft.target);
    final existing = mayHaveMoved ? await _now(draft.target) : await info(draft.target);
    if (existing == null) {
      await rename(draft.path, draft.target);
      return draft.target;
    }
    if (!replace || !existing.isStill(draft.replaces)) throw const FileProblemException(FileProblem.exists);
    final old = _beside(draft.target);
    await rename(draft.target, old);
    try {
      await rename(draft.path, draft.target);
    } catch (_) {
      await rename(old, draft.target);
      rethrow;
    }
    await _removeOrList(old);
    return draft.target;
  }

  Future<void> _removeOrList(String path) async {
    try {
      await removeFile(path);
    } catch (e) {
      if (problemOf(e) != FileProblem.notFound) undeleted.add(_uris[path]!);
    }
  }

  @override
  Future<void> discard(Draft draft) async {
    if (!draft.inPlace && _uris.containsKey(draft.path)) await removeFile(draft.path);
  }
}

class PhoneDownloads extends DocumentStore {
  PhoneDownloads._(String root) : super._({'/': root});

  static const label = 'Download';

  static Future<bool> get available async => await DocumentStore._call<String>('downloads') != null;

  static Future<PhoneDownloads?> open() async => switch (await DocumentStore._call<String>('downloads')) {
    final root? => PhoneDownloads._(root),
    null => null,
  };

  @override
  String safeName(String name) {
    final safe = super.safeName(name);
    return safe.startsWith('.') ? '_$safe' : safe;
  }

  @override
  Future<String?> _find(String path) async {
    final known = _uris[path];
    if (known != null) return known;
    if (path == '/' || await _find(parentOf(path)) == null) return null;
    return (await _now(path))?.address;
  }

  @override
  Future<String> commit(Draft draft, int length, {bool replace = false}) async {
    final path = await super.commit(draft, length, replace: replace);
    final uri = _uris[path]!;
    final name = await DocumentStore.nameOf(uri);
    if (name == null || path.endsWith('/$name')) return path;
    _uris.remove(path);
    final given = joinRemote(parentOf(path), name);
    _uris[given] = uri;
    return given;
  }
}
