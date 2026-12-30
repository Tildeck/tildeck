import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart' show Draft;
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/ssh/file_browser.dart';

import 'fake_files.dart';

void main() {
  late TransferCenter center;
  late FakeLocalStore here;
  late FakeServer server;

  setUp(() {
    center = TransferCenter();
    here = FakeLocalStore();
    server = FakeServer();
  });

  List<Transfer> upload(List<String> paths, {String folder = '/home/deploy'}) =>
      center.copy([for (final path in paths) here.entries[path]!], from: here, to: server, folder: folder);

  Future<Conflict> question() async {
    for (var i = 0; i < 100 && center.waitingForAnswer?.question?.answered != false; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    return center.waitingForAnswer!.question!;
  }

  test('three run at once, and the next starts when one ends', () async {
    for (var i = 1; i <= 5; i++) {
      here.addFile('/me/$i.txt', 'file $i');
    }
    final gate = server.writesWaitFor = Completer();
    final started = upload([for (var i = 1; i <= 5; i++) '/me/$i.txt']);
    expect(center.running, hasLength(TransferCenter.maxRunning));
    expect([for (final t in started) t.state].where((s) => s == TransferState.queued), hasLength(2));
    gate.complete();
    await Future.wait([for (final t in started) t.finished]);
    expect(started.every((t) => t.state == TransferState.done), isTrue);
    expect(server.namesIn('/home/deploy'), ['1.txt', '2.txt', '3.txt', '4.txt', '5.txt']);
  });

  test('the connection is kept while a transfer needs it, also while paused, and let go at its end', () async {
    here.addFile('/me/a.txt', 'a' * 4000);
    server.writesWaitFor = Completer();
    final transfer = upload(['/me/a.txt']).single;
    await Future<void>.delayed(Duration.zero);
    expect(server.holds, 1);
    center.pause(transfer);
    await Future<void>.delayed(Duration.zero);
    expect((transfer.state, server.holds), (TransferState.paused, 1));
    server.writesWaitFor = null;
    center.resume(transfer);
    await transfer.finished;
    expect((transfer.state, server.holds), (TransferState.done, 0));
    expect(server.textOf('/home/deploy/a.txt'), 'a' * 4000);
  });

  test('a waiting transfer can be paused too, and does not start by itself', () async {
    for (var i = 1; i <= 4; i++) {
      here.addFile('/me/$i.txt', 'file $i');
    }
    final gate = server.writesWaitFor = Completer();
    final started = upload([for (var i = 1; i <= 4; i++) '/me/$i.txt']);
    final waiting = started.firstWhere((t) => t.state == TransferState.queued);
    center.pause(waiting);
    gate.complete();
    await Future.wait([
      for (final t in started)
        if (t != waiting) t.finished,
    ]);
    expect(waiting.state, TransferState.paused);
    center.resume(waiting);
    await waiting.finished;
    expect(waiting.state, TransferState.done);
  });

  test('cancelling removes what arrived so far', () async {
    here.addFile('/me/a.txt', 'a' * 4000);
    server
      ..writesWaitFor = Completer()
      ..writesUntilGate = 2;
    final transfer = upload(['/me/a.txt']).single;
    await Future<void>.delayed(Duration.zero);
    while (transfer.done < 2048) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(server.namesIn('/home/deploy').single, matches(r'^\.tildeck-.*\.part$'));
    await center.cancel(transfer);
    expect(transfer.state, TransferState.cancelled);
    expect(server.namesIn('/home/deploy'), isEmpty);
  });

  test('a dropped connection keeps what arrived, and resuming sends only the rest', () async {
    here.addFile('/me/a.txt', '${'a' * 2048}${'b' * 2000}');
    server
      ..writesWaitFor = Completer()
      ..writesUntilGate = 2;
    final transfer = upload(['/me/a.txt']).single;
    while (transfer.done < 2048) {
      await Future<void>.delayed(Duration.zero);
    }
    server.online = false;
    server.writesWaitFor!.complete();
    await transfer.finished;
    expect(
      (transfer.state, transfer.problem, transfer.done),
      (TransferState.interrupted, FileProblem.disconnected, 2048),
    );

    server
      ..online = true
      ..writesWaitFor = Completer()
      ..writesUntilGate = 0;
    center.resume(transfer);
    await Future<void>.delayed(Duration.zero);
    expect(transfer.done, 2048, reason: 'it goes on from there');
    server.writesWaitFor!.complete();
    await transfer.finished;
    expect(server.textOf('/home/deploy/a.txt'), '${'a' * 2048}${'b' * 2000}');
    expect(server.namesIn('/home/deploy'), ['a.txt']);
  });

  test('resuming starts over when what arrived is gone', () async {
    here.addFile('/me/a.txt', '${'a' * 2048}${'b' * 2000}');
    server
      ..writesWaitFor = Completer()
      ..writesUntilGate = 2;
    final transfer = upload(['/me/a.txt']).single;
    while (transfer.done < 2048) {
      await Future<void>.delayed(Duration.zero);
    }
    server.online = false;
    server.writesWaitFor!.complete();
    await transfer.finished;

    final partial = server.namesIn('/home/deploy').single;
    await (server..online = true).removeFile('/home/deploy/$partial');
    final gate = server.writesWaitFor = Completer();
    server.writesUntilGate = 1;
    center.resume(transfer);
    while (server.namesIn('/home/deploy').isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(server.namesIn('/home/deploy').single, isNot(partial));
    gate.complete();
    await transfer.finished;
    expect(transfer.state, TransferState.done);
    expect(server.namesIn('/home/deploy'), ['a.txt']);
    expect(server.textOf('/home/deploy/a.txt'), '${'a' * 2048}${'b' * 2000}');
  });

  test('disconnecting everything leaves every transfer resumable', () async {
    for (var i = 1; i <= 4; i++) {
      here.addFile('/me/$i.txt', 'file $i');
    }
    server.writesWaitFor = Completer();
    final started = upload([for (var i = 1; i <= 4; i++) '/me/$i.txt']);
    await Future<void>.delayed(Duration.zero);
    center.disconnectAll();
    await Future.wait([for (final t in started) t.finished]);
    expect(started.every((t) => t.state == TransferState.interrupted && t.canResume), isTrue);
    expect(server.holds, 0);
  });

  test('one file that fails does not stop the rest of its folder, and trying again sends only that one', () async {
    here
      ..addFile('/me/site/a.txt', 'a')
      ..addFile('/me/site/locked.txt', 'secret')
      ..addFile('/me/site/deep/z.txt', 'z')
      ..refuses['/me/site/locked.txt'] = FileProblem.localDenied;
    final transfer = upload(['/me/site']).single;
    await transfer.finished;
    expect((transfer.state, transfer.problem), (TransferState.failed, FileProblem.localDenied));
    expect((transfer.files, transfer.filesDone, transfer.filesFailed), (3, 2, 1));
    expect(server.namesIn('/home/deploy/site'), ['a.txt', 'deep']);
    expect(server.namesIn('/home/deploy/site/deep'), ['z.txt']);

    here.refuses.clear();
    server.addFile('/home/deploy/site/a.txt', 'changed there meanwhile');
    center.resume(transfer);
    await transfer.finished;
    expect((transfer.state, transfer.filesDone), (TransferState.done, 3));
    expect(server.textOf('/home/deploy/site/a.txt'), 'changed there meanwhile');
    expect(server.textOf('/home/deploy/site/locked.txt'), 'secret');
  });

  test('many small files do not each redraw the list of transfers', () async {
    for (var i = 0; i < 500; i++) {
      here.addFile('/me/many/$i.txt', '$i');
    }
    var told = 0;
    center.addListener(() => told++);
    final clock = Stopwatch()..start();
    final transfer = upload(['/me/many']).single;
    await transfer.finished;
    expect(transfer.filesDone, 500);
    expect(told, lessThan(10 + clock.elapsedMilliseconds ~/ 100));
  });

  test('links inside a folder arrive as what they point to', () async {
    here
      ..addFile('/me/available/shop.conf', 'shop')
      ..addFile('/me/releases/5/index.html', 'five')
      ..addFile('/me/site/a.txt', 'a')
      ..addLink('/me/site/enabled.conf', '/me/available/shop.conf')
      ..addLink('/me/site/current', '/me/releases/5');
    final transfer = upload(['/me/site']).single;
    await transfer.finished;
    expect((transfer.state, transfer.leftOut), (TransferState.done, 0));
    expect(server.namesIn('/home/deploy/site'), ['a.txt', 'current', 'enabled.conf']);
    expect(server.textOf('/home/deploy/site/enabled.conf'), 'shop');
    expect(server.textOf('/home/deploy/site/current/index.html'), 'five');
  });

  test('a link that leads back, is broken, or cannot be opened is left out and counted', () async {
    here
      ..addFile('/me/site/a.txt', 'a')
      ..addFile('/me/data/b.txt', 'b')
      ..addFile('/me/secret/c.txt', 'c')
      ..addLink('/me/site/self', '/me/site')
      ..addLink('/me/site/up', '/me')
      ..addLink('/me/site/data', '/me/data')
      ..addLink('/me/data/back', '/me/site')
      ..addLink('/me/site/gone', '/me/nowhere')
      ..addLink('/me/site/secret', '/me/secret');
    here.refuses['/me/site/secret'] = FileProblem.denied;
    final transfer = upload(['/me/site']).single;
    await transfer.finished;
    expect((transfer.state, transfer.leftOut), (TransferState.done, 5));
    expect(server.namesIn('/home/deploy/site'), ['a.txt', 'data']);
    expect(server.namesIn('/home/deploy/site/data'), ['b.txt']);
  });

  test('folders that point to each other do not multiply', () async {
    const names = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    for (final name in names) {
      here.addFile('/me/store/$name/index.js', name);
    }
    for (final name in names) {
      for (final other in names) {
        here.addLink('/me/store/$name/$other', '/me/store/$other');
      }
    }
    final transfer = upload(['/me/store']).single;
    await transfer.finished;
    expect(transfer.state, TransferState.done);
    expect(transfer.files, lessThanOrEqualTo(names.length * 2));
  });

  test('one answer for the rest covers later questions of the same kind only', () async {
    here
      ..addFile('/me/a.txt', 'new a')
      ..addFile('/me/b.txt', 'new b')
      ..addFile('/me/site/c.txt', 'new c');
    server
      ..addFile('/home/deploy/a.txt', 'old a')
      ..addFile('/home/deploy/b.txt', 'old b')
      ..addFile('/home/deploy/site/c.txt', 'old c')
      ..addFile('/home/deploy/site/kept.txt', 'kept');
    final started = upload(['/me/a.txt', '/me/b.txt', '/me/site']);
    var asked = 0;
    while (started.any((t) => t.active)) {
      if (center.waitingForAnswer?.question case final question? when !question.answered) {
        asked++;
        question.answer(ConflictAnswer.replace, forRest: true);
      }
      await Future<void>.delayed(Duration.zero);
    }
    expect(asked, 2, reason: 'once for files and once for folders');
    expect(server.textOf('/home/deploy/a.txt'), 'new a');
    expect(server.textOf('/home/deploy/b.txt'), 'new b');
    expect(server.textOf('/home/deploy/site/c.txt'), 'new c');
    expect(server.namesIn('/home/deploy/site'), ['c.txt', 'kept.txt']);
  });

  test('a question goes away when its transfer is cancelled', () async {
    here.addFile('/me/a.txt', 'new');
    server.addFile('/home/deploy/a.txt', 'old');
    final transfer = upload(['/me/a.txt']).single;
    await question();
    await center.cancel(transfer);
    expect(center.waitingForAnswer, isNull);
    expect(server.textOf('/home/deploy/a.txt'), 'old');
  });

  test('keeping both numbers the new one, before its extension', () async {
    here.addFile('/me/a.txt', 'new');
    server
      ..addFile('/home/deploy/a.txt', 'old')
      ..addFile('/home/deploy/a (2).txt', 'older');
    final transfer = upload(['/me/a.txt']).single;
    (await question()).answer(ConflictAnswer.keepBoth);
    await transfer.finished;
    expect(server.namesIn('/home/deploy'), ['a (2).txt', 'a (3).txt', 'a.txt']);
    expect(server.textOf('/home/deploy/a (3).txt'), 'new');
  });

  test('ended transfers leave the list; those that can go on stay', () async {
    here.addFile('/me/a.txt', 'a');
    final done = upload(['/me/a.txt']).single;
    await done.finished;
    server.online = false;
    final cut = upload(['/me/a.txt'], folder: '/home/deploy/x').single;
    await cut.finished;
    center.clearEnded();
    expect(center.transfers, [cut]);
  });

  test('cancelling a transfer that waits behind the question of another ends it at once', () async {
    here
      ..addFile('/me/a.txt', 'new a')
      ..addFile('/me/b.txt', 'new b');
    server
      ..addFile('/home/deploy/a.txt', 'old a')
      ..addFile('/home/deploy/b.txt', 'old b');
    final started = upload(['/me/a.txt', '/me/b.txt']);
    await question();
    final asking = center.waitingForAnswer!;
    final behind = started.firstWhere((t) => t != asking);
    await center.cancel(behind).timeout(const Duration(seconds: 1));
    expect(behind.state, TransferState.cancelled);
    asking.question!.answer(ConflictAnswer.replace);
    await asking.finished;
    await Future<void>.delayed(Duration.zero);
    expect(center.waitingForAnswer, isNull);
    expect(server.textOf('/home/deploy/${behind.name}'), startsWith('old'));
  });

  test('one of two uploads to one name waits for the other to take it, and can be cancelled meanwhile', () async {
    final slow = _SlowToFinish()..addFile('/home/deploy/a.txt', 'old');
    here
      ..addFile('/me/x/a.txt', 'from x')
      ..addFile('/me/y/a.txt', 'from y');
    final started = center.copy(
      [here.entries['/me/x/a.txt']!, here.entries['/me/y/a.txt']!],
      from: here,
      to: slow,
      folder: '/home/deploy',
    );
    (await question()).answer(ConflictAnswer.replace, forRest: true);
    while (slow.finishing.isEmpty || started.any((t) => t.done < 6)) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    String contents(Transfer t) => here.textOf(t.entry.path);
    final first = started.singleWhere((t) => contents(t) == slow.textOf(slow.finishing.single.path));
    final second = started.singleWhere((t) => t != first);
    await center.cancel(second).timeout(const Duration(seconds: 1));
    expect(second.state, TransferState.cancelled);
    slow.mayFinish.complete();
    expect((await first.finished).state, TransferState.done);
    expect(slow.namesIn('/home/deploy'), ['a.txt']);
    expect(slow.textOf('/home/deploy/a.txt'), contents(first));

    final later = center.copy([second.entry], from: here, to: slow, folder: '/home/deploy').single;
    (await question()).answer(ConflictAnswer.replace);
    expect((await later.finished).state, TransferState.done);
    expect(slow.textOf('/home/deploy/a.txt'), contents(second));
  });

  test('a file that never stops changing is not passed off as a whole one', () async {
    here.addFile('/me/a.db', 'a' * 3000);
    var written = 0;
    here.whenRead = (path) {
      if (written < 2) here.addFile(path, '${++written}' * 3000);
    };
    final transfer = upload(['/me/a.db']).single;
    await transfer.finished;
    expect((transfer.state, transfer.problem), (TransferState.failed, FileProblem.changedMeanwhile));
    expect(server.namesIn('/home/deploy'), isEmpty);
    center.resume(transfer);
    await transfer.finished;
    expect(transfer.state, TransferState.done);
    expect(server.textOf('/home/deploy/a.db'), '2' * 3000);
  });

  test('pipes and devices are left out of a folder, and are no file to copy alone', () async {
    here
      ..addFile('/me/run/a.txt', 'a')
      ..addPipe('/me/run/control');
    final transfer = upload(['/me/run']).single;
    await transfer.finished;
    expect((transfer.state, transfer.leftOut), (TransferState.done, 1));
    final alone = upload(['/me/run/control']).single;
    await alone.finished;
    expect((alone.state, alone.problem), (TransferState.failed, FileProblem.notRegular));
  });

  test('a log that only grew while it was copied is done', () async {
    here.addFile('/me/app.log', 'a' * 3000);
    server.pieceSize = 333;
    final gate = server.writesWaitFor = Completer();
    server.writesUntilGate = 1;
    final transfer = upload(['/me/app.log']).single;
    while (transfer.done < 1024) {
      await Future<void>.delayed(Duration.zero);
    }
    here.addFile('/me/app.log', '${'a' * 3000}more');
    gate.complete();
    await transfer.finished;
    expect(transfer.state, TransferState.done);
    expect(server.textOf('/home/deploy/app.log'), startsWith('a' * 3000));
  });

  test('a log that only grew is done also in a folder that can be written but not read', () async {
    here.addFile('/me/app.log', 'a' * 3000);
    final gate = server.writesWaitFor = Completer();
    server
      ..writesUntilGate = 1
      ..writeOnly = true;
    final transfer = upload(['/me/app.log']).single;
    while (transfer.done < 1024) {
      await Future<void>.delayed(Duration.zero);
    }
    here.addFile('/me/app.log', '${'a' * 3000}more');
    gate.complete();
    await transfer.finished;
    expect(transfer.state, TransferState.done);
    expect(server.textOf('/home/deploy/app.log'), startsWith('a' * 3000));
  });

  for (final (what, contents) in [
    ('a larger file took its place', 'b' * 5000),
    ('it was also changed in the middle', '${'a' * 1500}b${'a' * 2499}'),
  ]) {
    test('a file that grew while it was copied because $what is copied again', () async {
      here
        ..addFile('/me/app.db', 'a' * 3000)
        ..pieceSize = 700;
      final gate = server.writesWaitFor = Completer();
      server.writesUntilGate = 1;
      final transfer = upload(['/me/app.db']).single;
      while (transfer.done < 700) {
        await Future<void>.delayed(Duration.zero);
      }
      here.addFile('/me/app.db', contents);
      gate.complete();
      await transfer.finished;
      expect(transfer.state, TransferState.done);
      expect(server.textOf('/home/deploy/app.db') == contents, isTrue);
    });
  }
  for (final (how, isLocal) in [
    ('an upload', (from: true, to: false)),
    ('a download', (from: false, to: true)),
    ('a copy between servers', (from: false, to: false)),
  ]) {
    for (final inFolder in [false, true]) {
      final what = '$how of ${inFolder ? 'a folder' : 'a file'}';
      late MemoryFiles from, to;
      late String target;

      Future<Transfer> replacing() async {
        from = isLocal.from ? here : FakeServer();
        to = isLocal.to ? here : server;
        target = inFolder ? '/there/site/a.txt' : '/there/a.txt';
        from.addFile('/mine/site/a.txt', 'a' * 4000);
        to
          ..addFile(target, 'the version that was approved')
          ..addFolder('/there');
        final source = inFolder ? '/mine/site' : '/mine/site/a.txt';
        final transfer = center.copy([from.entries[source]!], from: from, to: to, folder: '/there').single;
        if (inFolder) (await question()).answer(ConflictAnswer.replace);
        await question();
        return transfer;
      }

      Future<void> expectAskedAgain(Transfer transfer) async {
        center.resume(transfer);
        while (transfer.active && transfer.question == null) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(to.textOf(target), 'a newer version');
        expect(transfer.question?.existing?.size, 'a newer version'.length);
        transfer.question!.answer(ConflictAnswer.replace);
        expect((await transfer.finished).state, TransferState.done);
        expect(to.textOf(target), 'a' * 4000);
      }

      test('$what that failed asks again when the file to replace changed before the retry', () async {
        final transfer = await replacing();
        to.refuses[target] = FileProblem.denied;
        transfer.question!.answer(ConflictAnswer.replace, forRest: true);
        expect((await transfer.finished).state, TransferState.failed);
        to
          ..refuses.clear()
          ..addFile(target, 'a newer version');
        await expectAskedAgain(transfer);
      });

      test('$what that goes on from its partial file asks again when the file to replace changed', () async {
        final transfer = await replacing();
        to
          ..writesWaitFor = Completer()
          ..writesUntilGate = 2;
        transfer.question!.answer(ConflictAnswer.replace, forRest: true);
        while (transfer.done < 2048) {
          await Future<void>.delayed(Duration.zero);
        }
        center.pause(transfer);
        while (transfer.state != TransferState.paused) {
          await Future<void>.delayed(Duration.zero);
        }
        to
          ..writesWaitFor = null
          ..addFile(target, 'a newer version');
        await expectAskedAgain(transfer);
      });

      test('$what that failed asks nothing more when the file to replace is still the same', () async {
        final transfer = await replacing();
        to.refuses[target] = FileProblem.denied;
        transfer.question!.answer(ConflictAnswer.replace);
        await transfer.finished;
        to.refuses.clear();
        center.resume(transfer);
        while (transfer.active && transfer.question == null) {
          await Future<void>.delayed(Duration.zero);
        }
        expect((transfer.state, transfer.question), (TransferState.done, null));
        expect(to.textOf(target), 'a' * 4000);
      });
    }
  }
}

class _SlowToFinish extends FakeServer {
  final finishing = <Draft>[];
  final mayFinish = Completer<void>();

  @override
  Future<String> commit(Draft draft, int length) async {
    finishing.add(draft);
    await mayFinish.future;
    return super.commit(draft, length);
  }
}
