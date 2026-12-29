import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/entry.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/files/unfinished_downloads.dart';

import 'fake_files.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-unfinished'));
  tearDown(() => dir.delete(recursive: true));

  test('a download the app did not live to finish is removed at the next start, and nothing else', () async {
    final server = FakeServer({'/home/deploy/big.bin': 'x' * 8000});
    final gate = Completer<void>();
    server.whenRead = (_) => server.pieceSize = 1000;
    final journal = File('${dir.path}/unfinished.json');
    final center = TransferCenter();
    final first = UnfinishedDownloads(center, resolveFile: () async => journal);
    await first.start();
    final here = _SlowStore(gate.future);
    final transfer = center
        .copy([server.entries['/home/deploy/big.bin']!], from: server, to: here, folder: dir.path)
        .single;
    while (!journal.existsSync() || !journal.readAsStringSync().contains('.part')) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    first.dispose();
    final partial = dir.listSync().singleWhere((file) => isDraft(file.path));
    final mine = File('${dir.path}/mine.txt')..writeAsStringSync('mine');
    journal.writeAsStringSync(jsonEncode([...jsonDecode(journal.readAsStringSync()) as List, mine.path]));

    final next = UnfinishedDownloads(TransferCenter(), resolveFile: () async => journal);
    await next.start();
    addTearDown(next.dispose);
    expect(partial.existsSync(), isFalse);
    expect(mine.existsSync(), isTrue, reason: 'only what Tildeck named itself is ever removed');
    expect(jsonDecode(journal.readAsStringSync()), isEmpty);

    transfer.from.release();
    gate.complete();
  });

  test('a finished download is no longer listed', () async {
    final server = FakeServer({'/home/deploy/a.txt': 'a'});
    final journal = File('${dir.path}/unfinished.json');
    final center = TransferCenter();
    final downloads = UnfinishedDownloads(center, resolveFile: () async => journal);
    await downloads.start();
    addTearDown(downloads.dispose);
    final transfer = center
        .copy([server.entries['/home/deploy/a.txt']!], from: server, to: LocalStore.instance, folder: dir.path)
        .single;
    expect((await transfer.finished).state, TransferState.done);
    expect(center.unfinishedHere, isEmpty);
    expect(File('${dir.path}/a.txt').readAsStringSync(), 'a');
  });

  group('while a download runs', () {
    late FakeServer server;
    late TransferCenter center;
    late Completer<void> mayFinish;
    late File journal;

    setUp(() {
      server = FakeServer({'/home/deploy/a.txt': 'a', '/home/deploy/b.txt': 'b'})..addPipe('/home/deploy/pipe');
      center = TransferCenter();
      mayFinish = Completer();
      journal = File('${dir.path}/state/unfinished.json');
    });

    Transfer copy(String name) => center
        .copy([server.entries['/home/deploy/$name']!], from: server, to: _SlowStore(mayFinish.future), folder: dir.path)
        .single;

    const afterAWrite = Duration(milliseconds: 1300);

    Future<void> watch(Future<File> Function() resolveFile) async {
      final downloads = UnfinishedDownloads(center, resolveFile: resolveFile);
      await downloads.start();
      addTearDown(downloads.dispose);
    }

    Future<void> untilListed(int count) async {
      while (true) {
        try {
          if ((jsonDecode(journal.readAsStringSync()) as List).length == count) return;
        } on FileSystemException catch (_) {
        } on FormatException catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    test('a list that could not be written is written again', () async {
      final inTheWay = File('${dir.path}/state')..writeAsStringSync('');
      await watch(() async => journal);
      final transfer = copy('a.txt');
      await Future<void>.delayed(afterAWrite);
      await inTheWay.delete();
      await copy('pipe').finished;
      await untilListed(1);
      mayFinish.complete();
      await transfer.finished;
    });

    test('a list that is slow to write does not replace a later one', () async {
      final slow = Completer<void>();
      var writes = 0;
      await watch(() async {
        if (++writes == 2) await slow.future;
        return journal;
      });
      final transfers = [copy('a.txt')];
      await Future<void>.delayed(afterAWrite);
      transfers.add(copy('b.txt'));
      await Future<void>.delayed(afterAWrite);
      expect(journal.existsSync(), isFalse, reason: 'the later list waits for the slow one');
      slow.complete();
      await untilListed(2);
      mayFinish.complete();
      await Future.wait([for (final t in transfers) t.finished]);
    });
  });
}

class _SlowStore extends LocalStore {
  _SlowStore(this._gate);

  final Future<void> _gate;

  @override
  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions}) async {
    final draft = await super.draft(target, replaces: replaces);
    await File(draft.path).writeAsString('half');
    return draft;
  }

  @override
  Future<String> commit(Draft draft, int length) async {
    await _gate;
    return super.commit(draft, length);
  }
}
