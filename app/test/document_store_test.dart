import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/document_store.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/ssh/file_browser.dart';

import 'fake_documents.dart';
import 'fake_files.dart';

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

  test('a small file takes three calls to the phone: create, write, and rename', () async {
    for (var i = 0; i < 100; i++) {
      server.addFile('/home/deploy/many/$i.txt', '$i');
    }
    expect((await download('/home/deploy/many')).state, TransferState.done);
    expect(
      {for (final call in phone.calls) call: phone.calls.where((other) => other == call).length},
      {'list': 1, 'create': 101, 'info': lessThanOrEqualTo(8), 'writeAll': 100, 'rename': 100},
    );
    expect(phone.filesIn(phone.names.keys.firstWhere((uri) => phone.names[uri] == 'many')), {
      for (var i = 0; i < 100; i++) '$i.txt': '$i',
    });
  });

  test('a folder that is there already is listed once, however many of its files arrive at once', () async {
    final many = phone.add('root', 'many');
    for (var i = 0; i < 100; i++) {
      server.addFile('/home/deploy/many/$i.txt', '$i');
    }
    final transfer = center
        .copy([server.entries['/home/deploy/many']!], from: server, to: DocumentStore.folder('root'), folder: '/')
        .single;
    while (transfer.question == null) {
      await Future<void>.delayed(Duration.zero);
    }
    transfer.question!.answer(ConflictAnswer.replace);
    expect((await transfer.finished).state, TransferState.done);
    expect(phone.filesIn(many), hasLength(100));
    expect(phone.listings, 2, reason: 'the chosen folder and the one that is there');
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
