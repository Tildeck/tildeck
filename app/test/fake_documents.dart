import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('tildeck/documents');

class FakeDocuments {
  FakeDocuments() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call.method);
      return handle(call);
    });
  }

  final names = <String, String>{'root': 'Downloads'};
  final parents = <String, String>{};
  final folders = <String>{'root'};
  final contents = <String, List<int>>{};
  final open = <int, (String, int)>{};
  final modified = <String, int>{};
  final keeps = <String>{};
  var keepsAll = false;
  var lost = false;
  var renames = true;
  var renamesLeft = 1 << 30;
  var listings = 0;
  final calls = <String>[];
  var _next = 0;

  String add(String folder, String name, {String? text}) {
    final uri = 'content:${++_next}';
    names[uri] = name;
    parents[uri] = folder;
    text == null ? folders.add(uri) : contents[uri] = [...text.codeUnits];
    return uri;
  }

  void forget(String uri) {
    names.remove(uri);
    parents.remove(uri);
    contents.remove(uri);
  }

  Map<String, Object?> describe(String uri) => {
    'uri': uri,
    'name': names[uri],
    'folder': folders.contains(uri),
    'size': contents[uri]?.length,
    'modified': modified[uri] ?? 1000,
    'renames': renames,
  };

  Map<String, String> filesIn(String folder) => {
    for (final uri in contents.keys)
      if (parents[uri] == folder) names[uri]!: String.fromCharCodes(contents[uri]!),
  };

  Future<Object?> handle(MethodCall call) async {
    final a = (call.arguments as Map?) ?? const {};
    if (lost) throw PlatformException(code: 'access');
    switch (call.method) {
      case 'pickFiles':
        return [for (final uri in contents.keys) describe(uri)];
      case 'clipboard':
        return {
          'files': [for (final uri in contents.keys) describe(uri)],
          'pictures': true,
        };
      case 'takeShared':
        return [
          {
            'files': [for (final uri in contents.keys) describe(uri)],
            'text': 'a caption',
          },
        ];
      case 'list':
        listings++;
        return [
          for (final uri in parents.keys)
            if (parents[uri] == a['uri']) describe(uri),
        ];
      case 'info':
        return names.containsKey(a['uri']) ? describe(a['uri'] as String) : null;
      case 'find':
        final folder = a['folder'], name = a['name'];
        final uri = parents.keys.where((uri) => parents[uri] == folder && names[uri] == name).firstOrNull;
        return uri == null ? null : describe(uri);
      case 'create':
        return add(a['folder'] as String, a['name'] as String, text: a['isFolder'] == true ? null : '');
      case 'rename':
        if (!renames || renamesLeft-- <= 0) throw PlatformException(code: 'failed');
        names[a['uri'] as String] = a['name'] as String;
        return a['uri'];
      case 'delete':
        if (keepsAll || keeps.contains(a['uri'])) throw PlatformException(code: 'failed');
        if (!names.containsKey(a['uri'])) throw PlatformException(code: 'missing');
        forget(a['uri'] as String);
      case 'openRead' || 'openWrite':
        final uri = a['uri'] as String, offset = a['offset'] as int;
        if (call.method == 'openWrite') contents[uri] = contents[uri]!.sublist(0, offset);
        open[++_next] = (uri, offset);
        return _next;
      case 'read':
        final (uri, at) = open[a['id']]!;
        final all = contents[uri]!;
        if (at >= all.length) return null;
        final end = (at + (a['max'] as int)).clamp(0, all.length);
        open[a['id'] as int] = (uri, end);
        return Uint8List.fromList(all.sublist(at, end));
      case 'write':
        contents[open[a['id']]!.$1]!.addAll(a['bytes'] as Uint8List);
      case 'writeAll':
        final uri = a['uri'] as String;
        contents[uri] = [...contents[uri]!.sublist(0, a['offset'] as int), ...a['bytes'] as Uint8List];
      case 'close':
        open.remove(a['id']);
    }
    return null;
  }
}

class FakePhoneDownloads extends FakeDocuments {
  FakePhoneDownloads({this.android = 36});

  final int android;
  final own = <String>{};
  final pending = <String>{};
  var picked = 0;
  String? picks;
  void Function(String method)? whenAsked;

  String addOwn(String folder, String name, {required String text}) {
    final uri = add(folder, name, text: text);
    own.add(uri);
    return uri;
  }

  String? _at(String folder, bool Function(String name) called) =>
      parents.keys.where((uri) => parents[uri] == folder && !pending.contains(uri) && called(names[uri]!)).firstOrNull;

  String? _named(String folder, String name) =>
      _at(folder, (other) => other == name) ?? _at(folder, (other) => other.toLowerCase() == name.toLowerCase());

  String _free(String folder, String name) {
    final visible = name.startsWith('.') ? '_$name' : name;
    if (_named(folder, visible) == null) return visible;
    final dot = visible.lastIndexOf('.');
    return '${visible.substring(0, dot)} (1)${visible.substring(dot)}';
  }

  @override
  Map<String, Object?> describe(String uri) => {
    ...super.describe(uri),
    'foreign': contents.containsKey(uri) && !own.contains(uri),
  };

  @override
  Future<Object?> handle(MethodCall call) async {
    final a = (call.arguments as Map?) ?? const {};
    whenAsked?.call(call.method);
    void mine() {
      if (!own.contains(a['uri'])) throw PlatformException(code: 'access');
    }

    switch (call.method) {
      case 'downloads':
        return android < 29 ? null : 'root';
      case 'pickFolder':
        picked++;
        return switch (picks) {
          final name? => describe(add('elsewhere', name)),
          null => null,
        };
      case 'canUse':
        return names.containsKey(a['uri']);
      case 'find':
        final uri = _named(a['folder'] as String, a['name'] as String);
        return uri == null ? null : describe(uri);
      case 'create' when a['isFolder'] == false:
        final uri = addOwn(a['folder'] as String, a['name'] as String, text: '');
        pending.add(uri);
        return uri;
      case 'rename':
        mine();
        final uri = a['uri'] as String;
        if (!names.containsKey(uri)) throw PlatformException(code: 'missing');
        names[uri] = _free(parents[uri]!, a['name'] as String);
        pending.remove(uri);
        return uri;
      case 'delete' || 'openWrite' || 'writeAll':
        mine();
    }
    return super.handle(call);
  }
}
