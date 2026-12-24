import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/document_store.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/ssh/file_browser.dart';

import 'fake_files.dart';

const _channel = MethodChannel('tildeck/documents');

class FakeDocuments {
  FakeDocuments() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, _handle);
  }

  final names = <String, String>{'root': 'Downloads'};
  final parents = <String, String>{};
  final folders = <String>{'root'};
  final contents = <String, List<int>>{};
  final open = <int, (String, int)>{};
  var lost = false;
  var renames = true;
  var renamesLeft = 1 << 30;
  var listings = 0;
  var _next = 0;

  String add(String folder, String name, {String? text}) {
    final uri = 'doc${++_next}';
    names[uri] = name;
    parents[uri] = folder;
    text == null ? folders.add(uri) : contents[uri] = [...text.codeUnits];
    return uri;
  }

  Map<String, Object?> _describe(String uri) => {
    'uri': uri,
    'name': names[uri],
    'folder': folders.contains(uri),
    'size': contents[uri]?.length,
    'modified': 1000,
    'renames': renames,
  };

  Map<String, String> filesIn(String folder) => {
    for (final uri in contents.keys)
      if (parents[uri] == folder) names[uri]!: String.fromCharCodes(contents[uri]!),
  };

  Future<Object?> _handle(MethodCall call) async {
    final a = (call.arguments as Map?) ?? const {};
    if (lost) throw PlatformException(code: 'access');
    switch (call.method) {
      case 'pickFiles':
        return [for (final uri in contents.keys) _describe(uri)];
      case 'list':
        listings++;
        return [
          for (final uri in parents.keys)
            if (parents[uri] == a['uri']) _describe(uri),
        ];
      case 'info':
        return names.containsKey(a['uri']) ? _describe(a['uri'] as String) : null;
      case 'create':
        return add(a['folder'] as String, a['name'] as String, text: a['isFolder'] == true ? null : '');
      case 'rename':
        if (!renames || renamesLeft-- <= 0) throw PlatformException(code: 'failed');
        names[a['uri'] as String] = a['name'] as String;
        return a['uri'];
      case 'delete':
        names.remove(a['uri']);
        parents.remove(a['uri']);
        contents.remove(a['uri']);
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
      case 'close':
        open.remove(a['id']);
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeDocuments phone;
  late FakeServer server;
  late TransferCenter center;

  setUp(() {
    phone = FakeDocuments();
    server = FakeServer({'/home/deploy/site/a:b.txt': 'hello', '/home/deploy/big.bin': 'x' * 600000});
    center = TransferCenter();
  });

  Future<Transfer> download(String path) =>
      center.copy([server.entries[path]!], from: server, to: DocumentStore.folder('root'), folder: '/').single.finished;

  test('files and folders arrive in the chosen folder, in pieces, under their own names', () async {
    expect((await download('/home/deploy/big.bin')).state, TransferState.done);
    expect((await download('/home/deploy/site')).state, TransferState.done);
    expect(phone.filesIn('root'), {'big.bin': 'x' * 600000});
    final site = phone.names.keys.firstWhere((uri) => phone.names[uri] == 'site');
    expect(phone.filesIn(site), {'a_b.txt': 'hello'});
    expect(phone.open, isEmpty, reason: 'every stream is closed');
  });

  test('a taken name asks, and replacing leaves one file', () async {
    phone.add('root', 'big.bin', text: 'old');
    final transfer = center
        .copy([server.entries['/home/deploy/big.bin']!], from: server, to: DocumentStore.folder('root'), folder: '/')
        .single;
    while (transfer.question == null) {
      await Future<void>.delayed(Duration.zero);
    }
    transfer.question!.answer(ConflictAnswer.replace);
    await transfer.finished;
    expect(phone.filesIn('root'), {'big.bin': 'x' * 600000});
  });

  Future<Transfer> replacing(String text) async {
    phone.add('root', 'big.bin', text: text);
    final transfer = center
        .copy([server.entries['/home/deploy/big.bin']!], from: server, to: DocumentStore.folder('root'), folder: '/')
        .single;
    while (transfer.question == null) {
      await Future<void>.delayed(Duration.zero);
    }
    transfer.question!.answer(ConflictAnswer.replace);
    return transfer.finished;
  }

  test('a rename that fails at the end leaves the old file as it was', () async {
    phone.renamesLeft = 1;
    expect((await replacing('the old one')).state, TransferState.failed);
    expect(phone.filesIn('root').values, contains('the old one'));

    phone
      ..contents.clear()
      ..parents.clear()
      ..names.removeWhere((uri, _) => uri != 'root')
      ..renamesLeft = 1 << 30;
    phone.renamesLeft = 0;
    expect((await replacing('the old one')).state, TransferState.failed);
    expect(phone.filesIn('root'), {'big.bin': 'the old one'});
  });

  test('where nothing can be renamed, files arrive under their own names at once', () async {
    phone.renames = false;
    expect((await download('/home/deploy/big.bin')).state, TransferState.done);
    expect(phone.filesIn('root'), {'big.bin': 'x' * 600000});
    phone.contents.clear();
    phone.parents.clear();
    expect((await replacing('old')).state, TransferState.done);
    expect(phone.filesIn('root'), {'big.bin': 'x' * 600000});
  });

  test('a folder of many files is not listed again for each of them', () async {
    for (var i = 0; i < 200; i++) {
      server.addFile('/home/deploy/many/$i.txt', '$i');
    }
    expect((await download('/home/deploy/many')).state, TransferState.done);
    expect(phone.contents, hasLength(200));
    expect(phone.listings, 1);
  });

  test('files chosen on the phone upload, two of one name too', () async {
    phone
      ..add('one', 'photo.jpg', text: 'first')
      ..add('two', 'photo.jpg', text: 'second');
    final (store, entries) = (await DocumentStore.pickFiles())!;
    final started = center.copy(entries, from: store, to: server, folder: '/home/deploy');
    while (started.any((t) => t.active)) {
      final question = center.waitingForAnswer?.question;
      if (question?.answered == false) question!.answer(ConflictAnswer.keepBoth);
      await Future<void>.delayed(Duration.zero);
    }
    expect({server.textOf('/home/deploy/photo.jpg'), server.textOf('/home/deploy/photo (2).jpg')}, {'first', 'second'});
  });

  test('a folder the app may no longer use says so', () async {
    phone.lost = true;
    final transfer = await download('/home/deploy/big.bin');
    expect((transfer.state, transfer.problem), (TransferState.failed, FileProblem.folderAccessLost));
  });
}
