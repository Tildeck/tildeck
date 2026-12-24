import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

Future<SSHClient> signIn() => SshConnector(knownHosts: MemoryKnownHosts()).connect(
  ConnectionTarget(host: host!, port: port, username: user, password: password),
  promptHostKey: ({required target, required presented, required status, previous}) async => true,
);

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 4000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue, reason: 'it took too long');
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
      expect(down.linksLeftOut, 1);
      expect(await File('${local.path}/site/index.html').readAsString(), '<h1>hi</h1>');
      expect(await File('${local.path}/site/css/app.css').readAsString(), 'body{}');
      expect(await Directory('${local.path}/site/empty').exists(), isTrue);
    });

    test('entries copy from one server to another, folders whole, also when the pages are closed', () async {
      await run(
        'mkdir -p site/css dest && printf hi > site/index.html && printf "b{}" > site/css/a.css && chmod 700 site/index.html',
      );
      final source = FileBrowser(() => openSftpOn(client));
      final other = filesOver((_) => signIn());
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

    test('a download cut off by a dropped connection resumes on a new one', () async {
      await run('head -c 90000000 /dev/urandom > huge.bin');
      final signedIn = <SSHClient>[];
      final browser = filesOver((_) async {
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
      expect((await going.finished).state, TransferState.interrupted);
      expect(browser.dropped, isTrue);
      final arrived = going.done;
      expect(arrived, greaterThan(2 << 20));
      expect(local.listSync().single.path, endsWith('.part'), reason: 'kept for resuming');

      final folderBefore = browser.path;
      await browser.reconnect();
      expect((browser.dropped, browser.path, browser.entries.length), (false, folderBefore, 1));
      center.resume(going);
      expect((await going.finished).state, TransferState.done);
      expect(signedIn, hasLength(2));
      expect(
        (await Process.run('md5sum', ['${local.path}/huge.bin'])).stdout.toString().split(' ').first,
        await run('md5sum < huge.bin | cut -d" " -f1'),
      );
      expect(local.listSync(), hasLength(1));
    }, timeout: const Timeout(Duration(minutes: 2)));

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
        expect((file.text, file.crlf), ('a\nb\n', true));
        expect(await browser.saveText(file, 'a\nc\n'), isTrue);
        expect(utf8.decode(await client.run('cat ~/$folder/win.conf')), 'a\r\nc\r\n');
        expect(await run('stat -c %a win.conf && ls -A | wc -l'), '604\n3', reason: 'and nothing temporary is left');

        await run('printf theirs >> win.conf');
        expect(await browser.saveText(file, 'mine\n'), isFalse);
        expect(browser.problem, FileProblem.changed);
        expect(await run('cat win.conf'), contains('theirs'));
        expect(await browser.saveText(file, 'mine\n', overwrite: true), isTrue);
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

    test('saving through a link changes the file it points to, and the link stays', () async {
      await run('mkdir real && printf old > real/app.conf && ln -s real/app.conf app.conf');
      final browser = await browse();
      final file = (await browser.openText(browser.entries.firstWhere((e) => e.name == 'app.conf')))!;
      expect(await browser.saveText(file, 'new'), isTrue);
      expect(await run('test -L app.conf && cat real/app.conf'), 'new');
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

    test('an open file is still saved after the connection dropped', () async {
      await run('printf one > app.conf');
      final signedIn = <SSHClient>[];
      final browser = filesOver((_) async {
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
      final copy = await OpenedCopy.open(browser, browser.entries.single, local);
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
      await copy.upload(overwrite: true);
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
