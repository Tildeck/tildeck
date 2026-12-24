import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/document_store.dart';
import 'package:tildeck/files/file_store.dart' show isDraft;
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

  Future<Transfer> replacingWhile(void Function(String old) arrives, {bool renames = true}) async {
    phone.renames = renames;
    final old = phone.add('root', 'big.bin', text: 'old');
    final to = DocumentStore.folder('root');
    final transfer = center.copy([server.entries['/home/deploy/big.bin']!], from: server, to: to, folder: '/').single;
    while (transfer.question == null) {
      await Future<void>.delayed(Duration.zero);
    }
    if (renames) {
      server.whenRead = (_) => arrives(old);
    } else {
      arrives(old);
    }
    final first = transfer.question!..answer(ConflictAnswer.replace);
    while (transfer.state == TransferState.running && (transfer.question ?? first) == first) {
      await Future<void>.delayed(Duration.zero);
    }
    return transfer;
  }

  for (final renames in [true, false]) {
    final how = renames ? 'renamed' : 'only written';
    test('a file moved away before it was replaced stays whole where files can be $how', () async {
      final transfer = await replacingWhile((old) => phone.names[old] = 'mine.bin', renames: renames);
      expect(transfer.state, TransferState.done);
      expect(phone.filesIn('root'), {'mine.bin': 'old', 'big.bin': 'x' * 600000});
    });

    test('a file moved to another folder under its own name stays whole where files can be $how', () async {
      final kept = phone.add('root', 'kept');
      final transfer = await replacingWhile((old) => phone.parents[old] = kept, renames: renames);
      expect(transfer.state, TransferState.done);
      expect(phone.filesIn(kept), {'big.bin': 'old'});
      expect(phone.filesIn('root'), {'big.bin': 'x' * 600000});
    });

    test('another file under the name since the answer is asked about where files can be $how', () async {
      final transfer = await replacingWhile((old) {
        phone.contents[old] = [...'theirs'.codeUnits];
        phone.modified[old] = 2000;
      }, renames: renames);
      expect(phone.filesIn('root')['big.bin'], 'theirs');
      expect(transfer.question!.existing!.size, 'theirs'.length);
      transfer.question!.answer(ConflictAnswer.keepBoth);
      await transfer.finished;
      expect(phone.filesIn('root'), {'big.bin': 'theirs', 'big (2).bin': 'x' * 600000});
    });
  }

  test('a replaced file that cannot be deleted does not cost the download, and stays listed for removal', () async {
    final transfer = await replacingWhile(phone.keeps.add);
    expect(transfer.state, TransferState.done);
    expect(phone.filesIn('root')['big.bin'], 'x' * 600000);
    expect(center.unfinishedHere, [phone.keeps.single]);
  });

  test(
    'a file that can only be written in place is asked about again on a new try, since another app may have written it',
    () async {
      phone.renames = false;
      server.readsWaitFor = Completer();
      phone.add('root', 'big.bin', text: 'old');
      final transfer = center
          .copy([server.entries['/home/deploy/big.bin']!], from: server, to: DocumentStore.folder('root'), folder: '/')
          .single;
      while (transfer.question == null) {
        await Future<void>.delayed(Duration.zero);
      }
      transfer.question!.answer(ConflictAnswer.replace);
      while (transfer.halfWritten == null) {
        await Future<void>.delayed(Duration.zero);
      }
      final cancelled = center.cancel(transfer);
      server.readsWaitFor!.complete();
      server.readsWaitFor = null;
      await cancelled;
      expect((transfer.state, transfer.canRetry), (TransferState.cancelled, true));
      phone.contents[phone.names.entries.firstWhere((e) => e.value == 'big.bin').key] = [1, 2, 3, 4, 5];
      center.resume(transfer);
      while (transfer.active && transfer.question == null) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(transfer.question!.existing!.size, 5);
      transfer.question!.answer(ConflictAnswer.replace);
      await transfer.finished;
      expect(transfer.state, TransferState.done);
      expect(phone.filesIn('root'), {'big.bin': 'x' * 600000});
    },
  );

  test('a question cut off at the end is not asked again when the file is out of the way', () async {
    final transfer = await replacingWhile((old) => phone.modified[old] = 2000);
    expect(transfer.question, isNotNull);
    server.drop();
    while (transfer.state != TransferState.interrupted) {
      await Future<void>.delayed(Duration.zero);
    }
    phone.names[phone.names.entries.firstWhere((e) => e.value == 'big.bin').key] = 'mine.bin';
    server.online = true;
    center.resume(transfer);
    while (transfer.active && transfer.question == null) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(transfer.question, isNull);
    expect(phone.filesIn('root'), {'mine.bin': 'old', 'big.bin': 'x' * 600000});
  });

  test('a folder that lets nothing be renamed or deleted still takes files, and its trial file is listed', () async {
    phone
      ..renames = false
      ..keepsAll = true;
    expect((await download('/home/deploy/big.bin')).state, TransferState.done);
    expect(phone.filesIn('root')['big.bin'], 'x' * 600000);
    final trial = phone.names.entries.singleWhere((e) => isDraft(e.value)).key;
    expect(center.unfinishedHere, [trial]);
  });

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
