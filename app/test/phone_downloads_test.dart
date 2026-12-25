import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/files_platform.dart';
import 'package:tildeck/files/folder_view.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/files/unfinished_downloads.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ui/file_settings.dart';
import 'package:tildeck/ui/files_page.dart';

import 'fake_documents.dart';
import 'fake_files.dart';

class _Android extends FilesPlatform {
  const _Android();

  @override
  bool get isAndroid => true;

  @override
  bool get hasLocalFiles => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const platform = _Android();
  late FakePhoneDownloads phone;
  late FakeServer server;
  late TransferCenter center;
  late DeviceSettingsStore settings;

  setUp(() {
    phone = FakePhoneDownloads();
    server = FakeServer({'/home/deploy/a.txt': 'new', '/home/deploy/.bashrc': 'alias'});
    center = TransferCenter();
    settings = DeviceSettingsStore();
  });

  Future<Transfer> start(String path) async {
    final place = (await platform.downloadPlace(settings))!;
    return center.copy([server.entries[path]!], from: server, to: place.store, folder: place.folder).single;
  }

  Future<Conflict> question(Transfer transfer) async {
    while (transfer.question == null) {
      expect(transfer.active, isTrue);
      await Future<void>.delayed(Duration.zero);
    }
    return transfer.question!;
  }

  test('the first download goes to the phone\'s Downloads without a question', () async {
    final place = (await platform.downloadPlace(settings))!;
    expect((place.folder, place.label), ('/', 'Download'));
    expect((await (await start('/home/deploy/a.txt')).finished).state, TransferState.done);
    expect(phone.filesIn('root'), {'a.txt': 'new'});
    expect(phone.pending, isEmpty);
    expect(phone.picked, 0);
    expect(settings.value.downloadFolder, isNull, reason: 'it stays the default, not a choice');
    expect(await platform.asksForDownloadFolder(), isFalse);
  });

  test('a small file takes five calls to the phone, and none is a listing', () async {
    for (var i = 0; i < 100; i++) {
      server.addFile('/home/deploy/many/$i.txt', '$i');
    }
    final transfer = await (await start('/home/deploy/many')).finished;
    expect((transfer.state, transfer.filesDone), (TransferState.done, 100));
    int times(String call) => phone.calls.where((other) => other == call).length;
    expect((times('create'), times('writeAll'), times('rename')), (101, 100, 100));
    expect((times('openWrite'), times('write'), times('close'), times('list')), (0, 0, 0, 0));
    expect(times('find'), lessThanOrEqualTo(101));
    expect(times('info'), lessThanOrEqualTo(108));
  });

  test('a folder chosen with Download to is for that download only', () async {
    phone.picks = 'Trip';
    expect((await platform.downloadPlace(settings, choose: true))!.label, 'Trip');
    expect(settings.value.downloadFolder, isNull);
    expect((await platform.downloadPlace(settings))!.label, 'Download');
    expect(phone.picked, 1);

    final work = phone.add('elsewhere', 'Work');
    await settings.update(settings.value.copyWith(downloadFolder: () => work, downloadFolderName: () => 'Work'));
    expect((await platform.downloadPlace(settings, choose: true))!.label, 'Trip');
    expect(settings.value.downloadFolder, work);
    expect((await platform.downloadPlace(settings))!.label, 'Work');
    expect(phone.picked, 2);
  });

  test('an older Android, a request for another folder, and a chosen folder that is gone open the picker', () async {
    await platform.downloadPlace(settings, choose: true);
    expect(phone.picked, 1);
    await settings.update(settings.value.copyWith(downloadFolder: () => 'gone', downloadFolderName: () => 'Work'));
    phone.picks = 'Home';
    await platform.downloadPlace(settings);
    expect(phone.picked, 2);
    expect(settings.value.downloadFolderName, 'Home', reason: 'it takes the place of the folder that is gone');

    final old = FakePhoneDownloads(android: 28);
    expect(await platform.downloadPlace(DeviceSettingsStore()), isNull);
    expect(old.picked, 1);
    expect(await platform.asksForDownloadFolder(), isTrue);
  });

  test('a file Tildeck downloaded before is replaced, kept beside, or left', () async {
    phone.addOwn('root', 'a.txt', text: 'old');
    var transfer = await start('/home/deploy/a.txt');
    expect((await question(transfer)).canReplace, isTrue);
    transfer.question!.answer(ConflictAnswer.skip);
    await transfer.finished;
    expect(phone.filesIn('root'), {'a.txt': 'old'});

    transfer = await start('/home/deploy/a.txt');
    (await question(transfer)).answer(ConflictAnswer.replace);
    await transfer.finished;
    expect(phone.filesIn('root'), {'a.txt': 'new'});
    expect(phone.pending, isEmpty);

    transfer = await start('/home/deploy/a.txt');
    (await question(transfer)).answer(ConflictAnswer.keepBoth);
    await transfer.finished;
    expect(phone.filesIn('root'), {'a.txt': 'new', 'a (2).txt': 'new'});
  });

  test('a file of another app cannot be replaced, so that is not offered', () async {
    phone.add('root', 'A.txt', text: 'theirs');
    final transfer = await start('/home/deploy/a.txt');
    final asked = await question(transfer);
    expect(asked.canReplace, isFalse);
    asked.answer(ConflictAnswer.keepBoth);
    await transfer.finished;
    expect(phone.filesIn('root'), {'A.txt': 'theirs', 'a (2).txt': 'new'});
  });

  test('a hidden file arrives under the name Android gives it, and is asked about the next time', () async {
    final first = await start('/home/deploy/.bashrc');
    expect((await first.finished).result, '/_.bashrc');
    final second = await start('/home/deploy/.bashrc');
    (await question(second)).answer(ConflictAnswer.skip);
    await second.finished;
    expect(phone.filesIn('root'), {'_.bashrc': 'alias'});
  });

  test('a name taken while the file arrived is not written over, and the result says the real one', () async {
    server
      ..pieceSize = 1
      ..readsWaitFor = Completer();
    final transfer = await start('/home/deploy/a.txt');
    while (phone.pending.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    phone.whenAsked = (method) {
      if (method == 'rename') phone.add('root', 'a.txt', text: 'theirs');
    };
    server.readsWaitFor!.complete();
    expect((await transfer.finished).result, '/a (1).txt');
    expect(phone.filesIn('root'), {'a.txt': 'theirs', 'a (1).txt': 'new'});
  });

  test('a file that was to be replaced and is gone by the end does not cost the download', () async {
    final old = phone.addOwn('root', 'a.txt', text: 'old');
    server
      ..pieceSize = 1
      ..readsWaitFor = Completer();
    final transfer = await start('/home/deploy/a.txt');
    (await question(transfer)).answer(ConflictAnswer.replace);
    while (phone.pending.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    phone.forget(old);
    server.readsWaitFor!.complete();
    expect((await transfer.finished).state, TransferState.done);
    expect(phone.filesIn('root'), {'a.txt': 'new'});
    expect(phone.pending, isEmpty);
  });

  Future<Transfer> replacingWhile(void Function(String old) arrives) async {
    final old = phone.addOwn('root', 'a.txt', text: 'old');
    server
      ..pieceSize = 1
      ..readsWaitFor = Completer();
    final transfer = await start('/home/deploy/a.txt');
    (await question(transfer)).answer(ConflictAnswer.replace);
    while (phone.pending.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    arrives(old);
    server.readsWaitFor!.complete();
    while (transfer.state == TransferState.running && transfer.question == null) {
      await Future<void>.delayed(Duration.zero);
    }
    return transfer;
  }

  test('a download renamed while a new one was to replace it keeps its contents', () async {
    final transfer = await replacingWhile((old) => phone.names[old] = 'keep.txt');
    expect(transfer.state, TransferState.done);
    expect(phone.filesIn('root'), {'keep.txt': 'old', 'a.txt': 'new'});
  });

  test('a file another app made under the name since the answer is left alone', () async {
    final transfer = await replacingWhile((old) {
      phone.forget(old);
      phone.add('root', 'a.txt', text: 'theirs');
    });
    expect(transfer.question!.canReplace, isFalse);
    transfer.question!.answer(ConflictAnswer.keepBoth);
    await transfer.finished;
    expect(phone.filesIn('root'), {'a.txt': 'theirs', 'a (2).txt': 'new'});
  });

  test('two downloads of one name at once ask, and both are kept', () async {
    server
      ..addFile('/home/deploy/x/a.txt', 'from x')
      ..addFile('/home/deploy/y/a.txt', 'from y');
    final started = [await start('/home/deploy/x/a.txt'), await start('/home/deploy/y/a.txt')];
    while (started.any((t) => t.active)) {
      final question = center.waitingForAnswer?.question;
      if (question?.answered == false) question!.answer(ConflictAnswer.keepBoth);
      await Future<void>.delayed(Duration.zero);
    }
    expect(phone.filesIn('root').keys.toSet(), {'a.txt', 'a (2).txt'});
    expect(phone.filesIn('root').values.toSet(), {'from x', 'from y'});
    expect(started.map((t) => t.result).toSet(), {'/a.txt', '/a (2).txt'});
  });

  for (final (answer, wasThere, asksAgain) in [
    (ConflictAnswer.replace, true, true),
    (ConflictAnswer.replace, false, true),
    (ConflictAnswer.keepBoth, false, false),
    (ConflictAnswer.skip, false, false),
  ]) {
    final what = wasThere ? 'changed' : 'appeared';
    test('${answer.name} for all ${asksAgain ? 'does not answer' : 'answers'} for a file that $what since', () async {
      server
        ..addFile('/home/deploy/a.txt', 'new a')
        ..addFile('/home/deploy/b.txt', 'b' * 2000)
        ..readsWaitFor = Completer();
      phone.addOwn('root', 'a.txt', text: 'old a');
      var b = wasThere ? phone.addOwn('root', 'b.txt', text: 'old b') : null;
      final place = (await platform.downloadPlace(settings))!;
      final started = center.copy(
        [server.entries['/home/deploy/a.txt']!, server.entries['/home/deploy/b.txt']!],
        from: server,
        to: place.store,
        folder: place.folder,
      );
      while (center.waitingForAnswer == null) {
        await Future<void>.delayed(Duration.zero);
      }
      center.waitingForAnswer!.question!.answer(answer, forRest: true);
      while (started.first.active || phone.pending.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      b ??= phone.addOwn('root', 'b.txt', text: '');
      phone.contents[b] = [...'theirs'.codeUnits];
      server.readsWaitFor!.complete();
      while (started.last.active && started.last.question == null) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(phone.filesIn('root')['b.txt'], 'theirs');
      expect(started.last.question != null, asksAgain);
      started.last.question?.answer(ConflictAnswer.skip);
      await started.last.finished;
      expect(phone.filesIn('root'), {
        ...switch (answer) {
          ConflictAnswer.replace => {'a.txt': 'new a'},
          ConflictAnswer.keepBoth => {'a.txt': 'old a', 'a (2).txt': 'new a', 'b (2).txt': 'b' * 2000},
          ConflictAnswer.skip => {'a.txt': 'old a'},
        },
        'b.txt': 'theirs',
      });
    });
  }

  test('an unfinished file that cannot be deleted is tried again at the next start', () async {
    final dir = await Directory.systemTemp.createTemp('tildeck-downloads');
    addTearDown(() => dir.delete(recursive: true));
    final journal = File('${dir.path}/unfinished.json');
    final downloads = UnfinishedDownloads(center, resolveFile: () async => journal);
    await downloads.start();
    server
      ..pieceSize = 1
      ..readsWaitFor = Completer();
    final transfer = await start('/home/deploy/a.txt');
    while (phone.pending.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    final part = phone.pending.single;
    phone.keeps.add(part);
    await center.cancel(transfer);
    center.clearEnded();
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    downloads.dispose();
    expect(jsonDecode(journal.readAsStringSync()), [part]);

    phone.keeps.clear();
    final next = UnfinishedDownloads(TransferCenter(), resolveFile: () async => journal);
    await next.start();
    addTearDown(next.dispose);
    expect(phone.names.containsKey(part), isFalse);
    expect(jsonDecode(journal.readAsStringSync()), isEmpty);
  });

  test('an unfinished file that is already gone is not said to be left behind', () async {
    server
      ..pieceSize = 1
      ..readsWaitFor = Completer();
    final transfer = await start('/home/deploy/a.txt');
    while (phone.pending.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    phone.forget(phone.pending.single);
    await center.cancel(transfer);
    expect(transfer.leftover, isNull);
    expect(center.unfinishedHere, isEmpty);
  });

  test('an unfinished file that is skipped at the end and cannot be deleted is tried again too', () async {
    server
      ..pieceSize = 1
      ..readsWaitFor = Completer();
    final transfer = await start('/home/deploy/a.txt');
    while (phone.pending.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    final part = phone.pending.single;
    phone.keeps.add(part);
    phone.addOwn('root', 'a.txt', text: 'meanwhile');
    server.readsWaitFor!.complete();
    (await question(transfer)).answer(ConflictAnswer.skip);
    await transfer.finished;
    expect(transfer.state, TransferState.skipped);
    expect(center.unfinishedHere, [part]);
  });

  test('a folder arrives with its subfolders, and a second time it merges without listing', () async {
    server
      ..addFile('/home/deploy/site/index.html', '<p>')
      ..addFile('/home/deploy/site/css/main.css', 'p {}')
      ..addFolder('/home/deploy/site/empty');
    expect((await (await start('/home/deploy/site')).finished).state, TransferState.done);
    String folder(String name) => phone.folders.firstWhere((uri) => phone.names[uri] == name);
    expect(phone.filesIn(folder('site')), {'index.html': '<p>'});
    expect(phone.filesIn(folder('css')), {'main.css': 'p {}'});
    expect(phone.parents[folder('empty')], folder('site'));

    server.addFile('/home/deploy/site/new.txt', 'n');
    final again = await start('/home/deploy/site');
    (await question(again)).answer(ConflictAnswer.replace);
    while (again.active) {
      if (again.question case final open? when !open.answered) open.answer(ConflictAnswer.replace, forRest: true);
      await Future<void>.delayed(Duration.zero);
    }
    expect(again.state, TransferState.done);
    expect(phone.filesIn(folder('site')), {'index.html': '<p>', 'new.txt': 'n'});
    expect(phone.folders, hasLength(4));
    expect(phone.listings, 0);
  });

  test('a download cut off goes on in the same unfinished file', () async {
    server.addFile('/home/deploy/big.bin', 'x' * 900000);
    server
      ..pieceSize = 50000
      ..mayReconnect = false;
    final transfer = await start('/home/deploy/big.bin');
    var writes = 0;
    phone.whenAsked = (method) {
      if (method == 'write' && ++writes == 3) server.drop();
    };
    await transfer.finished;
    expect(transfer.state, TransferState.interrupted);
    expect(transfer.done, greaterThan(0));
    final part = phone.pending.single;
    expect(center.unfinishedHere, [part]);

    server.online = true;
    center.resume(transfer);
    expect((await transfer.finished).state, TransferState.done);
    expect(phone.filesIn('root'), {'big.bin': 'x' * 900000});
    expect(phone.own, {part});
  });

  test('what an earlier run left unfinished is removed, and nothing else', () async {
    final part = phone.addOwn('root', draftName().substring(1), text: 'half');
    phone.pending.add(part);
    final whole = phone.addOwn('root', 'a.txt', text: 'whole');
    final dir = await Directory.systemTemp.createTemp('tildeck-downloads');
    addTearDown(() => dir.delete(recursive: true));
    final journal = File('${dir.path}/unfinished.json')..writeAsStringSync(jsonEncode([part, whole]));
    final downloads = UnfinishedDownloads(center, resolveFile: () async => journal);
    await downloads.start();
    addTearDown(downloads.dispose);
    expect(phone.filesIn('root'), {'a.txt': 'whole'});
    expect(jsonDecode(journal.readAsStringSync()), isEmpty);
  });

  testWidgets('a finished download says where it is, under the name it has there', (tester) async {
    windowOf(tester, phoneSize);
    await settings.update(settings.value.copyWith(filesView: const FolderView(showHidden: true)));
    final browser = FakeServerBrowser(server);
    addTearDown(browser.dispose);
    await tester.pumpWidget(
      fakeApp(
        FilesPage(
          browser: browser,
          title: 'deploy@example.com',
          settings: settings,
          platform: platform,
          center: center,
        ),
        platform: TargetPlatform.android,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('entryMenu-.bashrc')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('action-download')));
    await tester.pumpAndSettle();
    expect(phone.filesIn('root'), {'_.bashrc': 'alias'});
    expect(find.text('Saved to Download/_.bashrc'), findsOneWidget);
  });

  for (final (android, text) in [(36, "The system's Downloads folder"), (28, 'Asked for at the first download')]) {
    testWidgets('on Android API $android the settings say: $text', (tester) async {
      FakePhoneDownloads(android: android);
      await tester.pumpWidget(
        fakeApp(
          Scaffold(
            body: FileSettings(device: const DeviceSettings(), onChanged: (_) {}, platform: platform),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
    });
  }
}
