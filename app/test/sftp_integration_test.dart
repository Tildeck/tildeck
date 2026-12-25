import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/files_platform.dart';
import 'package:tildeck/files/opened_copy.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/local/local_browser.dart' show folderLabel;
import 'package:tildeck/ssh/file_browser.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/shared_connection.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/server_picker.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];

Future<SSHClient> signIn({SlowLink? over}) => SshConnector(knownHosts: MemoryKnownHosts()).connect(
  ConnectionTarget(
    host: over == null ? host! : InternetAddress.loopbackIPv4.address,
    port: over?.nearPort ?? port,
    username: user,
    password: password,
  ),
  promptHostKey: ({required target, required presented, required status, previous}) async => true,
);

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 4000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue, reason: 'it took too long');
}

class SlowLink {
  SlowLink._(this._server);

  static const bytesPerSecond = 2000 * 1000;
  static const delay = Duration(milliseconds: 20);

  final ServerSocket _server;
  final _sockets = <Socket>[];

  int get nearPort => _server.port;

  static Future<SlowLink> start() async {
    final link = SlowLink._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    link._server.listen((near) async {
      final far = await Socket.connect(host!, port);
      link._sockets.addAll([near, far]);
      for (final socket in [near, far]) {
        socket.setOption(SocketOption.tcpNoDelay, true);
        socket.done.ignore();
      }
      _carry(near, far);
      _carry(far, near);
    });
    return link;
  }

  static void _carry(Socket from, Socket to) {
    final clock = Stopwatch()..start();
    final onTheWay = Queue<Uint8List>();
    var freeAt = Duration.zero;
    from
        .asyncExpand((chunk) async* {
          for (var at = 0; at < chunk.length; at += 4096) {
            yield chunk.sublist(at, min(at + 4096, chunk.length));
          }
        })
        .asyncMap((piece) async {
          final start = freeAt > clock.elapsed ? freeAt : clock.elapsed;
          freeAt = start + Duration(microseconds: piece.length * 1000000 ~/ bytesPerSecond);
          onTheWay.add(piece);
          Timer(freeAt + delay - clock.elapsed, () => to.add(onTheWay.removeFirst()));
          final ahead = freeAt - clock.elapsed;
          if (ahead > const Duration(milliseconds: 5)) await Future<void>.delayed(ahead);
        })
        .listen((_) {}, onError: (_) {}, onDone: to.destroy);
  }

  Future<void> stop() async {
    await _server.close();
    for (final socket in _sockets) {
      socket.destroy();
    }
  }
}

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('SFTP', skip: skip, () {
    late SSHClient client;
    late Directory local;
    late String folder;
    late TransferCenter center;
    final here = LocalStore.instance;

    setUp(() async {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
      client = await signIn();
      local = await Directory.systemTemp.createTemp('tildeck-sftp');
      folder = 'tildeck-sftp-${Random().nextInt(1 << 32)}';
      center = TransferCenter();
      await client.run('mkdir ~/$folder');
    });

    tearDown(() async {
      await client.run('chmod -R u+w ~/$folder; rm -rf ~/$folder');
      client.close();
      await local.delete(recursive: true);
    });

    FileBrowser files() {
      final browser = FileBrowser(() => openSftpOn(client));
      addTearDown(browser.dispose);
      return browser;
    }

    Future<FileBrowser> browse([String inside = '']) async {
      final browser = files();
      await browser.start();
      await browser.goTo('$folder$inside');
      expect(browser.problem, isNull);
      return browser;
    }

    Future<String> run(String command) async => utf8.decode(await client.run('cd ~/$folder && $command')).trim();

    Future<Transfer> upload(FileBrowser to, String path) async {
      final chosen = await localChoice([path]);
      return center.copy(chosen.entries, from: here, to: to.store, folder: to.path!).single.finished;
    }

    Future<Transfer> download(FileBrowser from, String name) => center
        .copy([from.entries.firstWhere((e) => e.name == name)], from: from.store, to: here, folder: local.path)
        .single
        .finished;

    Future<Conflict> question() async {
      bool asks() => center.waitingForAnswer?.question?.answered == false;
      await until(asks);
      return center.waitingForAnswer!.question!;
    }

    test('browse, create a folder, upload, download, and report what fails', () async {
      final browser = files();
      await browser.start();
      final home = browser.path!;
      expect(home, startsWith('/'));
      await browser.open(joinRemote(home, folder));
      await browser.createFolder('inside');
      expect(browser.entries.single.isDirectory, isTrue);
      await browser.open(joinRemote(browser.path!, 'inside'));
      expect(browser.entries, isEmpty);

      final content = List<int>.generate(300 * 1024, (i) => (i * 31) % 251);
      final report = File('${local.path}/report.bin')..writeAsBytesSync(content);
      expect((await upload(browser, report.path)).state, TransferState.done);
      await until(() => browser.entries.isNotEmpty);
      final listed = browser.entries.single;
      expect((listed.name, listed.size, listed.isDirectory), ('report.bin', content.length, false));

      await report.delete();
      final down = await download(browser, 'report.bin');
      expect((down.state, down.done, down.result), (TransferState.done, content.length, report.path));
      expect(await report.readAsBytes(), content);
      expect(await run('ls -A inside'), 'report.bin', reason: 'nothing temporary is left');

      await browser.up();
      expect(browser.path, joinRemote(home, folder));
      await browser.open(joinRemote(home, 'no-such-folder-here'));
      expect(browser.problem, FileProblem.notFound);
      await browser.open('/root');
      expect(browser.problem, FileProblem.denied);
    });

    group('over a slow connection', () {
      late SlowLink link;
      late FileBrowser browser;

      setUp(() async {
        link = await SlowLink.start();
        final slow = await signIn(over: link);
        browser = FileBrowser(() => openSftpOn(slow));
        await run('mkdir many && cd many && touch \$(seq 1 90) && head -c 30000000 /dev/zero > ../big.bin');
        await browser.start();
        await browser.goTo(folder);
      });

      tearDown(() async {
        await center.cancelAll().timeout(const Duration(seconds: 5), onTimeout: () {});
        browser.dispose();
        await link.stop();
      });

      Future<void> opensAFolderSoonBeside(Transfer large) async {
        await until(() => large.done > 1000 * 1000);
        final clock = Stopwatch()..start();
        final before = large.done;
        expect(await browser.store.list('${browser.path}/many'), hasLength(90));
        expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
        await Future<void>.delayed(const Duration(seconds: 1));
        final speed = (large.done - before) / clock.elapsed.inSeconds;
        expect(speed, greaterThan(SlowLink.bytesPerSecond / 2), reason: 'the large file goes on at speed');
      }

      test('a folder opens soon while a large file downloads', () async {
        final big = browser.entries.firstWhere((e) => e.name == 'big.bin');
        await opensAFolderSoonBeside(center.copy([big], from: browser.store, to: here, folder: local.path).single);
      });

      test('a folder opens soon while a large file uploads', () async {
        final big = File('${local.path}/up.bin')..writeAsBytesSync(Uint8List(30 * 1000 * 1000));
        final chosen = await localChoice([big.path]);
        await opensAFolderSoonBeside(
          center.copy(chosen.entries, from: here, to: browser.store, folder: browser.path!).single,
        );
      });

      test('a download goes on at speed beside an upload', () async {
        final up = File('${local.path}/up.bin')..writeAsBytesSync(Uint8List(30 * 1000 * 1000));
        final chosen = await localChoice([up.path]);
        final upload = center.copy(chosen.entries, from: here, to: browser.store, folder: browser.path!).single;
        await until(() => upload.done > 1000 * 1000);
        final big = browser.entries.firstWhere((e) => e.name == 'big.bin');
        final download = center.copy([big], from: browser.store, to: here, folder: local.path).single;
        await Future<void>.delayed(const Duration(seconds: 4));
        expect(download.done, greaterThan(2 * SlowLink.bytesPerSecond));
      });
    });

    test('a name that is taken asks, up and down: replace, keep both, or skip', () async {
      await run('printf theirs > a.txt && chmod 640 a.txt');
      final mine = File('${local.path}/a.txt')..writeAsStringSync('mine');
      final browser = await browse();

      final skipped = upload(browser, mine.path);
      final asked = await question();
      expect((asked.name, asked.isFolder, asked.existing!.size, asked.incoming!.size), ('a.txt', false, 6, 4));
      expect(await run('cat a.txt'), 'theirs', reason: 'nothing is replaced before the answer');
      asked.answer(ConflictAnswer.skip);
      expect((await skipped).state, TransferState.skipped);

      final both = upload(browser, mine.path);
      (await question()).answer(ConflictAnswer.keepBoth);
      expect((await both).result, endsWith('/a (2).txt'));
      expect(await run('cat a.txt "a (2).txt"'), 'theirsmine');

      final replaced = upload(browser, mine.path);
      (await question()).answer(ConflictAnswer.replace);
      expect((await replaced).state, TransferState.done);
      expect(await run('cat a.txt && stat -c " %a" a.txt'), 'mine 640', reason: 'the file keeps its permissions');

      await run('printf newer > a.txt');
      await browser.refresh();
      final down = download(browser, 'a.txt');
      (await question()).answer(ConflictAnswer.keepBoth);
      expect((await down).result, '${local.path}/a (2).txt');
      expect(mine.readAsStringSync(), 'mine');
    });

    for (final how in ['an upload', 'a download', 'a copy between servers']) {
      test('$how that goes on asks again when someone changed the file it was to replace', () async {
        await run('mkdir there && head -c 40000000 /dev/zero > big.bin && printf approved > real.bin');
        await run('ln -s ../real.bin there/big.bin');
        final browser = await browse(), other = await browse('/there');
        final mine = File('${local.path}/big.bin')..writeAsBytesSync(List.filled(how == 'an upload' ? 40000000 : 8, 0));
        final fromServer = browser.entries.singleWhere((e) => e.name == 'big.bin');
        final transfer = switch (how) {
          'an upload' => upload(other, mine.path),
          'a download' => download(browser, 'big.bin'),
          _ => center.copy([fromServer], from: browser.store, to: other.store, folder: other.path!).single.finished,
        };
        (await question()).answer(ConflictAnswer.replace);
        final going = center.transfers.first;
        await until(() => going.done > 1 << 20);
        center.pause(going);
        await until(() => going.state == TransferState.paused);
        how == 'a download' ? mine.writeAsStringSync('newer there') : await run('printf "newer there" > there/big.bin');
        center.resume(going);
        final asked = await question();
        expect(asked.existing!.size, 'newer there'.length);
        final now = how == 'a download' ? mine.readAsStringSync() : await run('cat there/big.bin');
        expect(now, 'newer there');
        asked.answer(ConflictAnswer.replace);
        expect((await transfer).state, TransferState.done);
        expect(how == 'a download' ? mine.lengthSync() : int.parse(await run('wc -c < there/big.bin')), 40000000);
        expect(await run('readlink there/big.bin'), '../real.bin');
      });
    }

    for (final (what, before, meanwhile, changed) in [
      ('a newer file', 'printf approved > big.bin', 'printf private > new && chmod 600 new && mv new big.bin', true),
      ('a file that was not there', 'true', 'printf private > big.bin && chmod 600 big.bin', true),
      ('the same file, made private', 'printf approved > big.bin', 'chmod 600 big.bin', false),
    ]) {
      test('$what that is replaced after a pause keeps its permissions', () async {
        await run(before);
        final browser = await browse();
        final transfer = upload(browser, (File('${local.path}/big.bin')..writeAsBytesSync(Uint8List(40000000))).path);
        if (browser.entries.isNotEmpty) (await question()).answer(ConflictAnswer.replace);
        await until(() => center.transfers.firstOrNull != null && center.transfers.single.done > 1 << 20);
        final going = center.transfers.single;
        center.pause(going);
        await until(() => going.state == TransferState.paused);
        await run(meanwhile);
        center.resume(going);
        if (changed) (await question()).answer(ConflictAnswer.replace);
        expect((await transfer).state, TransferState.done);
        expect(await run('stat -c "%s %a" big.bin && ls -A | wc -l'), '40000000 600\n1');
      });
    }

    test('folders merge, and one answer serves the rest', () async {
      await run(
        'mkdir -p site/css && printf old > site/index.html && printf old > site/css/app.css && printf x > site/extra',
      );
      final site = Directory('${local.path}/site')..createSync();
      Directory('${site.path}/css').createSync();
      Directory('${site.path}/empty').createSync();
      File('${site.path}/index.html').writeAsStringSync('new');
      File('${site.path}/css/app.css').writeAsStringSync('new');
      File('${site.path}/css/more.css').writeAsStringSync('new');
      final browser = await browse();
      final going = upload(browser, site.path);
      final folderAsked = await question();
      expect((folderAsked.isFolder, folderAsked.canReplace), (true, true));
      folderAsked.answer(ConflictAnswer.replace);
      final fileAsked = await question();
      expect(fileAsked.isFolder, isFalse);
      fileAsked.answer(ConflictAnswer.replace, forRest: true);
      final done = await going;
      expect((done.state, done.files, done.filesDone), (TransferState.done, 3, 3));
      expect(
        await run('cd site && find . | sort | tr "\n" " " && cat index.html css/app.css extra'),
        '. ./css ./css/app.css ./css/more.css ./empty ./extra ./index.html newnewx',
      );
    });

    test('a folder goes down whole, without its links', () async {
      await run(
        'mkdir -p site/css site/empty && printf "<h1>hi</h1>" > site/index.html && '
        'printf "body{}" > site/css/app.css && ln -s /etc site/link',
      );
      final down = await download(await browse(), 'site');
      expect((down.state, down.files, down.filesDone, down.total), (TransferState.done, 2, 2, 17));
      expect(down.leftOut, 1);
      expect(await File('${local.path}/site/index.html').readAsString(), '<h1>hi</h1>');
      expect(await File('${local.path}/site/css/app.css').readAsString(), 'body{}');
      expect(await Directory('${local.path}/site/empty').exists(), isTrue);
    });

    test('entries copy from one server to another, folders whole, also when the pages are closed', () async {
      await run(
        'mkdir -p site/css dest && printf hi > site/index.html && printf "b{}" > site/css/a.css && chmod 700 site/index.html',
      );
      final source = FileBrowser(() => openSftpOn(client));
      final other = filesOver((_, {required attended}) => signIn());
      await source.start();
      await source.goTo(folder);
      await other.start();
      await other.goTo('$folder/dest');
      final site = source.entries.firstWhere((e) => e.name == 'site');
      final copy = center.copy([site], from: source.store, to: other.store, folder: other.path!).single;
      source.dispose();
      other.dispose();
      expect((await copy.finished).state, TransferState.done);
      expect((copy.direction, copy.files, copy.total), (TransferDirection.copy, 2, 5));
      expect(
        await run('cd dest && find . | sort | tr "\n" " " && stat -c %a site/index.html'),
        '. ./site ./site/css ./site/css/a.css ./site/index.html 700',
      );
      expect(other.store.connected, isFalse, reason: 'its own connection closed with the last transfer');
      expect(client.isClosed, isFalse, reason: 'the terminal keeps its connection');
    });

    test(
      'a paused upload goes on where it stopped, and a cancelled one leaves nothing',
      () async {
        final content = List<int>.generate(24 << 20, (i) => (i * 7) % 253);
        final big = File('${local.path}/big.bin')..writeAsBytesSync(content);
        final browser = await browse();
        final chosen = await localChoice([big.path]);
        final going = center.copy(chosen.entries, from: here, to: browser.store, folder: browser.path!).single;
        await until(() => going.done > 1 << 20);
        center.pause(going);
        await until(() => going.state == TransferState.paused);
        final arrived = going.done;
        expect(arrived, inExclusiveRange(1 << 20, content.length));
        expect(await run('ls -A'), matches(r'^\.tildeck-[0-9a-f]{12}\.part$'));
        center.resume(going);
        expect((await going.finished).state, TransferState.done);
        expect(
          await run('md5sum < big.bin | cut -d" " -f1'),
          (await Process.run('md5sum', [big.path])).stdout.toString().split(' ').first,
        );

        final again = center.copy(chosen.entries, from: here, to: browser.store, folder: '${browser.path}').single;
        (await question()).answer(ConflictAnswer.keepBoth);
        await until(() => again.done > 1 << 20);
        await center.cancel(again);
        expect(again.state, TransferState.cancelled);
        expect(await run('ls -A'), 'big.bin');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'a download cut off by a dropped connection goes on by itself on a new one',
      () async {
        await run('head -c 90000000 /dev/urandom > huge.bin');
        final signedIn = <SSHClient>[];
        final browser = filesOver((_, {required attended}) async {
          final next = await signIn();
          signedIn.add(next);
          return next;
        });
        addTearDown(browser.dispose);
        await browser.start();
        await browser.goTo(folder);
        final going = center.copy([browser.entries.single], from: browser.store, to: here, folder: local.path).single;
        await until(() => going.done > 2 << 20);
        signedIn.single.close();
        await until(() => going.state == TransferState.interrupted);
        expect(browser.dropped, isTrue);
        final arrived = going.done;
        expect(arrived, greaterThan(2 << 20));
        expect(local.listSync().single.path, endsWith('.part'), reason: 'kept for resuming');

        final folderBefore = browser.path;
        expect((await going.finished).state, TransferState.done);
        expect((browser.dropped, browser.path, browser.entries.length), (false, folderBefore, 1));
        expect(signedIn, hasLength(2));
        expect(
          (await Process.run('md5sum', ['${local.path}/huge.bin'])).stdout.toString().split(' ').first,
          await run('md5sum < huge.bin | cut -d" " -f1'),
        );
        expect(local.listSync(), hasLength(1));
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'a folder of small files and a large file on one connection both go on after a few seconds without a network',
      () async {
        await run(
          'mkdir -p many/deep && for i in \$(seq 600); do printf "%s" "\$i" > many/\$i; echo "\$i" > many/deep/\$i; done; '
          'head -c 300000000 /dev/urandom > huge.bin',
        );
        final signedIn = <SSHClient>[];
        var tries = 0, away = false;
        final browser = filesOver((_, {required attended}) async {
          tries++;
          if (away) throw const ConnectException(ConnectProblem.unreachable);
          final next = await signIn();
          signedIn.add(next);
          return next;
        });
        addTearDown(browser.dispose);
        await browser.start();
        await browser.goTo(folder);
        final both = center.copy(browser.entries, from: browser.store, to: here, folder: local.path);
        final many = both.firstWhere((t) => t.entry.isDirectory), huge = both.firstWhere((t) => t != many);
        await until(() => many.filesDone > 0 && huge.done > 2 << 20);
        away = true;
        signedIn.single.close();
        await until(() => both.every((t) => t.reconnecting));
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(tries, 1, reason: 'neither of them skips the wait');
        await until(() => tries == 2);
        away = false;
        await Future.wait([for (final t in both) t.finished]);
        expect({for (final t in both) t.state}, {TransferState.done});
        expect((tries, signedIn.length), (3, 2));
        const sums = 'find . -type f -exec md5sum {} + | sort';
        final arrived = await Process.run('sh', ['-c', sums], workingDirectory: local.path);
        expect(arrived.stdout.toString().trim(), await run(sums));
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('two downloads of the same name at once do not share a file', () async {
      await run(
        'mkdir a b && head -c 3000000 /dev/zero | tr "\\0" a > a/x.bin && head -c 3000000 /dev/zero | tr "\\0" b > b/x.bin',
      );
      final a = await browse('/a'), b = await browse('/b');
      final both = [
        for (final from in [a, b])
          center.copy([from.entries.single], from: from.store, to: here, folder: local.path).single,
      ];
      (await question()).answer(ConflictAnswer.keepBoth);
      await Future.wait([for (final t in both) t.finished]);
      expect(both.map((t) => t.state), everyElement(TransferState.done));
      expect(both.map((t) => t.result).toSet(), {'${local.path}/x.bin', '${local.path}/x (2).bin'});
      for (final (i, transfer) in both.indexed) {
        final bytes = await File(transfer.result!).readAsBytes();
        expect(bytes.length, 3000000);
        expect(bytes.toSet(), {'ab'.codeUnitAt(i)}, reason: 'whole, from its own folder');
      }
      expect(local.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
    });

    test('uploads of one name at once each keep their file', () async {
      final paths = <String>[];
      for (var i = 0; i < 10; i++) {
        for (final from in ['a', 'b']) {
          final file = File('${local.path}/$from/$i.txt')..createSync(recursive: true);
          paths.add((file..writeAsStringSync('$from$i ')).path);
        }
      }
      final to = await browse();
      final chosen = await localChoice(paths);
      final started = center.copy(chosen.entries, from: here, to: to.store, folder: to.path!);
      (await question()).answer(ConflictAnswer.keepBoth, forRest: true);
      await Future.wait([for (final t in started) t.finished]);
      expect(started.map((t) => t.state), everyElement(TransferState.done));
      expect(started.map((t) => t.result).toSet(), hasLength(20));
      expect((await run('cat *.txt')).split(' ').toSet(), {
        for (var i = 0; i < 10; i++) ...['a$i', 'b$i'],
      });
      expect(await run('ls -A | wc -l'), '20', reason: 'nothing temporary is left');
    });

    test('two uploads over one file that can only be written in place leave one of them, whole', () async {
      await run('mkdir closed && printf old > closed/x.bin && chmod 555 closed');
      final to = await browse('/closed');
      final paths = <String>[];
      for (final (from, size) in [('short', 1000000), ('long', 6000000)]) {
        final file = File('${local.path}/$from/x.bin')..createSync(recursive: true);
        paths.add((file..writeAsBytesSync(List.filled(size, from.codeUnitAt(0)))).path);
      }
      final chosen = await localChoice(paths);
      final started = center.copy(chosen.entries, from: here, to: to.store, folder: to.path!);
      (await question()).answer(ConflictAnswer.replace, forRest: true);
      expect([1000000, 6000000], contains((await question()).existing!.size), reason: 'the first of them is whole');
      center.waitingForAnswer!.question!.answer(ConflictAnswer.replace);
      await Future.wait([for (final t in started) t.finished]);
      expect(started.map((t) => t.state), everyElement(TransferState.done));
      expect(await run('tr -s sl < closed/x.bin && wc -c < closed/x.bin'), anyOf('s1000000', 'l6000000'));
    });

    test('a folder with hostile names downloads inside its target only', () async {
      await client.run(
        "mkdir -p ~/$folder/evil/sub && cd ~/$folder/evil && "
        r"printf a > '..\..\escape.cmd' && printf b > 'C:x' && printf c > CON && printf d > 'a:b' && "
        r"printf e > 'a_b' && printf f > 'sub/..\..\..\deep.cmd'",
      );
      final down = await download(await browse(), 'evil');
      expect((down.state, down.filesDone), (TransferState.done, 6));
      expect(local.listSync().map((e) => folderLabel(e.path, local: true)), ['evil']);
      final names = Directory('${local.path}/evil')
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.path.substring(local.path.length + 6).replaceAll(r'\', '/'))
          .toSet();
      expect(names, hasLength(6));
      expect(names.every((n) => !n.contains(r'\') && !n.contains(':')), isTrue, reason: '$names');
      expect(names, containsAll(['_CON', 'a_b', 'a_b (2)']), reason: 'two names that end up the same both stay');
    });

    test('the folder tells its free space, and its entries their owner', () async {
      await run('touch mine');
      final browser = await browse();
      expect(browser.entries.single.owner, user);
      expect(browser.entries.single.group, isNotEmpty);
      await until(() => browser.space != null);
      expect(browser.space!.total, greaterThan(browser.space!.free));
    });

    test('rename, permissions, hidden files, sorting, going to a path, and deleting a folder tree', () async {
      await client.run(
        'mkdir -p ~/$folder/tree/inner && printf 12345 > ~/$folder/big.txt && printf 1 > ~/$folder/a.txt && '
        'printf x > ~/$folder/tree/inner/deep.txt && touch ~/$folder/.hidden && '
        'ln -s ~/$folder/tree ~/$folder/link-to-tree && touch -d 2020-01-01 ~/$folder/a.txt',
      );
      final browser = await browse();
      expect(browser.problem, isNull);
      expect(browser.path, endsWith('/$folder'));

      List<String> names() => browser.entries.map((e) => e.name).toList();
      expect(names(), ['link-to-tree', 'tree', 'a.txt', 'big.txt'], reason: 'folders first; dotfiles hidden');
      browser.setShowHidden(true);
      expect(names(), contains('.hidden'));
      browser.setShowHidden(false);
      browser.setSortBy(SortBy.size);
      expect(names().sublist(2), ['big.txt', 'a.txt'], reason: 'largest first');
      browser.setSortBy(SortBy.modified);
      expect(names().last, 'a.txt', reason: 'oldest last');

      RemoteEntry entry(String name) => browser.entries.firstWhere((e) => e.name == name);
      await browser.rename(entry('a.txt'), 'b.txt');
      expect(names(), contains('b.txt'));
      await browser.rename(entry('b.txt'), 'big.txt');
      expect(browser.problem, FileProblem.exists, reason: 'a rename never replaces another file');
      await browser.rename(entry('b.txt'), '../escape.txt');
      expect(browser.problem, FileProblem.badName, reason: 'a name, not a path');

      await browser.setPermissions(entry('big.txt'), 0x1c0); // 0700
      expect(entry('big.txt').permissions, 0x1c0);
      expect(permissionString(entry('big.txt').permissions!), 'rwx------');
      expect((await client.run('stat -c %a ~/$folder/big.txt').then(utf8.decode)).trim(), '700');

      await browser.delete(entry('link-to-tree'));
      expect(names(), isNot(contains('link-to-tree')));
      expect((await client.run('cat ~/$folder/tree/inner/deep.txt').then(utf8.decode)), 'x');

      await browser.delete(entry('tree'));
      expect(browser.problem, isNull);
      expect(names(), ['big.txt', 'b.txt'], reason: 'still by date: the renamed file kept its old one');
      expect((await client.run('ls -A ~/$folder').then(utf8.decode)).split('\n').where((l) => l.isNotEmpty).toSet(), {
        '.hidden',
        'b.txt',
        'big.txt',
      });
    });

    test(
      'a text file keeps its line ends and permissions, and a change on the server is not overwritten unasked',
      () async {
        await run(
          r"printf 'a\r\nb\r\n' > win.conf && chmod 604 win.conf && head -c 11000000 /dev/zero | tr '\0' x > big.txt && "
          r"printf 'x\0y' > bin.dat",
        );
        final browser = await browse();
        RemoteEntry entry(String name) => browser.entries.firstWhere((e) => e.name == name);
        final file = (await browser.openText(entry('win.conf')))!;
        expect((file.text, file.lineEnds.usual), ('a\nb\n', '\r\n'));
        expect(await browser.saveText(file, 'a\nc\n'), isTrue);
        expect(utf8.decode(await client.run('cat ~/$folder/win.conf')), 'a\r\nc\r\n');
        expect(await run('stat -c %a win.conf && ls -A | wc -l'), '604\n3', reason: 'and nothing temporary is left');

        await run('printf theirs >> win.conf');
        expect(await browser.saveText(file, 'mine\n'), isFalse);
        expect(browser.problem, FileProblem.changed);
        expect(await run('cat win.conf'), contains('theirs'));
        file.approveFound();
        expect(await browser.saveText(file, 'mine\n'), isTrue);
        expect(await run('cat win.conf'), 'mine');

        expect(await browser.openText(entry('big.txt')), isNull);
        expect(browser.problem, FileProblem.tooLarge);
        expect(await browser.openText(entry('bin.dat')), isNull);
        expect(browser.problem, FileProblem.notText);
      },
    );

    test('a Latin-1 file is edited in Latin-1, and nothing it cannot hold is written', () async {
      await run(r"printf 'caf\351' > menu.txt");
      final browser = await browse();
      final file = (await browser.openText(browser.entries.single))!;
      expect((file.text, file.encoding), ('caf\u00e9', TextEncoding.latin1));
      expect(await browser.saveText(file, 'caf\u00e9 cr\u00e8me'), isTrue);
      expect(await client.run('cat ~/$folder/menu.txt'), latin1.encode('caf\u00e9 cr\u00e8me'));
      expect(await browser.saveText(file, '5 \u20ac'), isFalse);
      expect(browser.problem, FileProblem.notEncodable);
      expect(await client.run('cat ~/$folder/menu.txt'), latin1.encode('caf\u00e9 cr\u00e8me'));
    });

    test('saving through a link changes the file it points to and keeps its permissions, and the link stays', () async {
      await run('mkdir real && printf old > real/app.conf && chmod 600 real/app.conf && ln -s real/app.conf app.conf');
      final browser = await browse();
      final link = browser.entries.firstWhere((e) => e.name == 'app.conf');
      expect((link.isLink, link.permissions), (true, 0x180), reason: 'what the permissions dialog starts from');
      final file = (await browser.openText(link))!;
      expect(await browser.saveText(file, 'new'), isTrue);
      expect(await run('test -L app.conf && cat real/app.conf && stat -c " %a" real/app.conf'), 'new 600');

      final mine = File('${local.path}/app.conf')..writeAsStringSync('mine');
      final replaced = upload(browser, mine.path);
      (await question()).answer(ConflictAnswer.replace);
      expect((await replaced).state, TransferState.done);
      expect(await run('test -L app.conf && cat real/app.conf && stat -c " %a" real/app.conf'), 'mine 600');

      final other = await browse('/real');
      final copy = center.copy([link], from: browser.store, to: other.store, folder: other.path!).single;
      (await question()).answer(ConflictAnswer.keepBoth);
      expect((await copy.finished).state, TransferState.done);
      expect(await run('stat -c "%a %F" "real/app (2).conf"'), '600 regular file');
    });

    test('a link to nothing yet makes its file, with ordinary permissions', () async {
      await run('mkdir real && ln -s real/new.conf new.conf');
      final browser = await browse();
      final mine = File('${local.path}/new.conf')..writeAsStringSync('mine');
      final going = upload(browser, mine.path);
      (await question()).answer(ConflictAnswer.replace);
      expect((await going).state, TransferState.done);
      expect(await run('test -L new.conf && cat real/new.conf && stat -c " %a" real/new.conf'), 'mine 644');
    });

    test('a change of the same length behind a link is noticed before saving', () async {
      await run('mkdir real && printf port=80 > real/app.conf && ln -s real/app.conf app.conf');
      final browser = await browse();
      final file = (await browser.openText(browser.entries.firstWhere((e) => e.name == 'app.conf')))!;
      await run('printf port=81 > real/app.conf && touch -d 2030-01-01 real/app.conf');
      expect(await browser.saveText(file, 'port=82'), isFalse);
      expect(browser.problem, FileProblem.changed);
      expect(await run('cat real/app.conf'), 'port=81');
    });

    test('the set-user, set-group and sticky bits stay', () async {
      await run('mkdir shared && chmod 2775 shared && printf old > tool && chmod 4755 tool');
      final browser = await browse();
      RemoteEntry entry(String name) => browser.entries.firstWhere((e) => e.name == name);
      await browser.setPermissions(entry('shared'), entry('shared').permissions!);
      expect(await run('stat -c %a shared'), '2775');
      final file = (await browser.openText(entry('tool')))!;
      expect(await browser.saveText(file, 'new'), isTrue);
      expect(await run('cat tool && stat -c " %a" tool'), 'new 4755');
    });

    test('a private folder stays private on another server, also one that takes no new files', () async {
      await run(
        'mkdir -p dest priv/open priv/closed && printf x > priv/closed/f && chmod 700 priv && '
        'chmod 750 priv/open && chmod 550 priv/closed',
      );
      final source = await browse(), other = await browse('/dest');
      final copy = center.copy(
        [source.entries.firstWhere((e) => e.name == 'priv')],
        from: source.store,
        to: other.store,
        folder: other.path!,
      );
      expect((await copy.single.finished).state, TransferState.done);
      expect(
        await run('cd dest && stat -c "%a %n" priv priv/open priv/closed | tr "\n" " " && cat priv/closed/f'),
        '700 priv 750 priv/open 550 priv/closed x',
      );
    });

    test('pipes in a folder are left out, and never opened', () async {
      await run('mkdir spool && printf a > spool/a.txt && mkfifo spool/pipe && printf z > spool/z.txt');
      final browser = await browse();
      final down = await download(browser, 'spool').timeout(const Duration(seconds: 15));
      expect((down.state, down.files, down.leftOut), (TransferState.done, 2, 1));
      await browser.goTo('spool');
      final pipe = browser.entries.firstWhere((e) => e.name == 'pipe');
      expect(await browser.openText(pipe).timeout(const Duration(seconds: 5)), isNull);
      expect(browser.problem, FileProblem.notRegular);
      expect((await download(browser, 'pipe')).problem, FileProblem.notRegular);
    });

    test('a full disk says so, and ends the folder there', () async {
      final folderThere = '/dev/shm/$folder';
      final free = int.parse(
        await run(
          "df -B1 --output=avail /dev/shm 2>/dev/null | tail -1 || df -k /dev/shm | awk 'NR==2 {print \$4 * 1024}'",
        ),
      );
      expect(free, lessThan(1 << 30), reason: 'a small disk to fill');
      addTearDown(() => run('rm -rf $folderThere'));
      await run('mkdir $folderThere && head -c ${free - (3 << 20)} /dev/zero > $folderThere/fill');
      final big = Directory('${local.path}/big')..createSync();
      for (var i = 0; i < 40; i++) {
        File('${big.path}/$i.bin').writeAsBytesSync(List.filled(512 * 1024, 7));
      }
      final browser = files();
      await browser.open(folderThere);
      final going = await upload(browser, big.path);
      expect((going.state, going.problem), (TransferState.failed, FileProblem.noSpace));
      expect(going.filesFailed, 0, reason: 'it did not go on to try the rest');
      expect(await run('ls -A $folderThere/big | grep -c part || true'), '0');
    });

    test(
      'disconnecting during an upload does not sign in again, and a failed sign-in later keeps what arrived',
      () async {
        var signIns = 0;
        var reachable = true;
        final browser = filesOver((_, {required attended}) async {
          if (!reachable) throw const ConnectException(ConnectProblem.unreachable);
          signIns++;
          return signIn();
        });
        addTearDown(browser.dispose);
        await browser.start();
        await browser.goTo(folder);
        final big = File('${local.path}/big.bin')..writeAsBytesSync(List.filled(60 << 20, 5));
        final chosen = await localChoice([big.path]);
        final going = center.copy(chosen.entries, from: here, to: browser.store, folder: browser.path!).single;
        await until(() => going.done > 1 << 20);
        center.disconnectAll();
        browser.disconnect();
        await going.finished;
        await Future<void>.delayed(const Duration(seconds: 2));
        expect((signIns, browser.store.connected), (1, false));

        reachable = false;
        final arrived = going.done;
        center.resume(going);
        await until(() => going.reconnecting && going.state == TransferState.interrupted);
        expect((going.state, going.connectProblem), (TransferState.interrupted, ConnectProblem.unreachable));
        expect((going.done, going.leftover), (arrived, null));

        reachable = true;
        center.resume(going);
        expect((await going.finished).state, TransferState.done);
        expect(await run('ls -A && wc -c < big.bin'), 'big.bin\n${60 << 20}');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    for (final throughLink in [false, true]) {
      final what = throughLink ? 'a link to a file' : 'a file';
      test(
        '$what written in place and cut off says that it is only partly replaced, and can be tried again',
        () async {
          await run('mkdir closed && head -c 40000000 /dev/zero > closed/big.bin && ln -s closed/big.bin big.bin');
          await run('touch -d 2020-01-01 closed/big.bin && chmod 555 closed');
          final browser = await browse(throughLink ? '' : '/closed');
          final written = await run('realpath closed/big.bin');
          final big = File('${local.path}/big.bin')..writeAsBytesSync(List.filled(40000000, 5));
          final chosen = await localChoice([big.path]);
          final going = center.copy(chosen.entries, from: here, to: browser.store, folder: browser.path!).single;
          (await question()).answer(ConflictAnswer.replace);
          await until(() => going.done > 1 << 20);
          await center.cancel(going);
          expect((going.state, going.halfWritten), (TransferState.cancelled, written));
          expect(going.canRetry, isTrue);
          if (throughLink) await run('chmod 755 closed');
          center.resume(going);
          (await question()).answer(ConflictAnswer.replace);
          expect((await going.finished).state, TransferState.done);
          expect(going.halfWritten, isNull);
          expect(await run(r"tr -d '\005' < closed/big.bin | wc -c && readlink big.bin"), '0\nclosed/big.bin');
        },
        timeout: const Timeout(Duration(minutes: 2)),
      );
    }

    test('a file that changes while it is sent is sent again, whole', () async {
      final big = File('${local.path}/big.bin')..writeAsBytesSync(List.filled(60 << 20, 1));
      final browser = await browse();
      final chosen = await localChoice([big.path]);
      final going = center.copy(chosen.entries, from: here, to: browser.store, folder: browser.path!).single;
      await until(() => going.done > 4 << 20);
      big.writeAsBytesSync(List.filled(60 << 20, 2));
      expect((await going.finished).state, TransferState.done);
      expect(await run(r"tr -d '\002' < big.bin | wc -c"), '0');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a name in an old character set is explained, and the rest of its folder is deleted', () async {
      await client.run(
        "cd ~/$folder && mkdir old && cd old && printf a > \"\$(printf 'caf\\351.txt')\" && printf b > b.txt",
      );
      final browser = await browse();
      final down = await download(browser, 'old');
      expect((down.state, down.problem, down.filesDone), (TransferState.failed, FileProblem.oldCharacterSet, 1));
      await browser.delete(browser.entries.single);
      expect(browser.problem, FileProblem.oldCharacterSet);
      expect(await run('ls old | wc -l'), '1');
    });

    test('a folder file by file: a file there with the name of a folder is in the way', () async {
      await run('mkdir site && printf old > site/css');
      final site = Directory('${local.path}/site/css')..createSync(recursive: true);
      File('${site.path}/a.css').writeAsStringSync('new');
      final going = upload(await browse(), site.parent.path);
      (await question()).answer(ConflictAnswer.replace);
      expect(((await going).state, (await going).problem), (TransferState.failed, FileProblem.fileInTheWay));
      expect(await run('cat site/css'), 'old');
    });

    test('a large folder is deleted several files at a time, tells how far it is, and can be stopped', () async {
      await run('mkdir -p many/deep && cd many && seq 3000 | xargs touch && cd deep && seq 1000 | xargs touch');
      final browser = await browse();
      final counts = <(int, int)>{};
      void stopEarly() {
        if (browser.deleting case final now?) {
          counts.add((now.done, now.found));
          if (now.done > 500) now.stop();
        }
      }

      browser.addListener(stopEarly);
      await browser.delete(browser.entries.single);
      browser.removeListener(stopEarly);
      expect(browser.problem, isNull);
      expect(browser.deleting, isNull);
      expect(counts.last.$2, 4002);
      expect(int.parse(await run('find many | wc -l')), inExclusiveRange(1000, 3502));
      await browser.delete(browser.entries.single);
      expect(browser.entries, isEmpty);
    });

    test('in a folder that takes no new files, the file itself is written, shorter or longer', () async {
      await run('mkdir closed && printf 123456 > closed/app.conf && chmod 555 closed');
      final browser = await browse('/closed');
      final file = (await browser.openText(browser.entries.single))!;
      expect(await browser.saveText(file, '12'), isTrue);
      expect(await run('cat closed/app.conf'), '12');
      expect(await browser.saveText(file, '1234567890'), isTrue);
      expect(await run('cat closed/app.conf'), '1234567890');
      await run('chmod 755 closed');
    });

    test('a save that was cut off in place asks before it replaces what is there', () async {
      await run('mkdir closed && printf 123456 > closed/app.conf && chmod 555 closed');
      final browser = await browse('/closed');
      final file = (await browser.openText(browser.entries.single))!;
      Stream<Uint8List> cutOff() async* {
        yield utf8.encode('half of what is saved');
        throw const FileProblemException(FileProblem.noSpace);
      }

      await expectLater(browser.replaceContents(file, cutOff), throwsA(isA<FileProblemException>()));
      expect((file.halfWritten, await run('cat closed/app.conf')), (true, 'half of what is saved'));

      await run('printf "by someone else" > closed/app.conf');
      expect(await browser.saveText(file, 'mine'), isFalse);
      expect(browser.problem, FileProblem.changed);
      expect(await run('cat closed/app.conf'), 'by someone else');

      file.approveFound();
      await run('printf "by someone else again" > closed/app.conf');
      expect(await browser.saveText(file, 'mine'), isFalse, reason: 'only the version the user saw is approved');
      expect(await run('cat closed/app.conf'), 'by someone else again');

      file.approveFound();
      expect(await browser.saveText(file, 'mine'), isTrue);
      expect((file.halfWritten, await run('cat closed/app.conf')), (false, 'mine'));
      await run('chmod 755 closed');
    });

    test('an open file is still saved after the connection dropped', () async {
      await run('printf one > app.conf');
      final signedIn = <SSHClient>[];
      final browser = filesOver((_, {required attended}) async {
        final next = await signIn();
        signedIn.add(next);
        return next;
      });
      addTearDown(browser.dispose);
      await browser.start();
      await browser.goTo(folder);
      final file = (await browser.openText(browser.entries.single))!;
      signedIn.single.close();
      await until(() => browser.dropped);
      expect(await browser.saveText(file, 'two'), isTrue);
      expect(await run('cat app.conf'), 'two');
    });

    test('a copy opened in a program goes back at each save, never over a change on the server', () async {
      await run('printf one > notes.txt && chmod 600 notes.txt');
      final browser = await browse();
      final copy = (await OpenedCopy.open(browser, browser.entries.single, local))!;
      expect(await copy.file.readAsString(), 'one');
      await copy.check();
      expect(copy.state, CopyState.watching);

      await copy.file.writeAsString('two there');
      await copy.check();
      expect(copy.state, CopyState.uploaded);
      expect(await run('cat notes.txt && stat -c " %a" notes.txt'), 'two there 600');

      await run('printf "changed elsewhere" > notes.txt');
      await copy.file.writeAsString('three');
      await copy.check();
      expect(copy.state, CopyState.changedOnServer);
      expect(await run('cat notes.txt'), 'changed elsewhere');
      await copy.upload(approved: true);
      expect(await run('cat notes.txt'), 'three');

      await copy.file.writeAsString('four at last');
      await copy.close();
      expect(await run('cat notes.txt'), 'four at last', reason: 'the last save is not lost by closing');
      expect(await copy.file.parent.exists(), isFalse);
      expect(browser.opened, isEmpty);
    });
  });

  test('permissions read as ls shows them', () {
    expect(permissionString(0x1ed), 'rwxr-xr-x'); // 0755
    expect(permissionString(0x1a4), 'rw-r--r--'); // 0644
    expect(permissionString(0), '---------');
  });

  test('remote paths are POSIX on every platform', () {
    expect(joinRemote('/', 'a'), '/a');
    expect(joinRemote('/home/x', 'a'), '/home/x/a');
    expect(parentOf('/home/x'), '/home');
    expect(parentOf('/home'), '/');
    expect(parentOf('/'), '/');
  });
}
