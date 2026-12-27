import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart' show MissingPlatformDirectoryException;
import 'package:sodium/sodium_sumo.dart' show SecureKey;
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/terminal/log_file.dart';
import 'package:tildeck/terminal/log_info.dart';
import 'package:tildeck/terminal/log_note.dart';
import 'package:tildeck/terminal/plain_logs.dart';
import 'package:tildeck/terminal/session_log.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'account_support.dart' show untilTrue;
import 'hosts_support.dart';
import 'log_support.dart';
import 'test_secrets.dart';

void main() {
  final at = DateTime(2026, 10, 2, 9);
  final password = testSecret();

  Future<(SessionLogs, Directory, PersonalVault)> withVault(
    List<VaultEntry> entries, {
    Future<int?> Function()? keepDays,
  }) async {
    final vault = await newVault(entries, password: password);
    final (logs, dir) = await newLogs(vault: vault, keepDays: keepDays);
    return (logs, dir, vault);
  }

  Future<Set<String>> textsIn(SessionLogs logs) async => {
    for (final log in await logs.saved()) (await logs.read(log)).text,
  };

  test('nothing on the disk shows what a log holds or whose it is', () async {
    final (logs, dir, _) = await withVault([sampleHost('web')]);
    final typed = testSecret();
    final log = await logs.start(label: 'ops@web.example.com', hostId: 'web');
    log
      ..hide([typed])
      ..addConnection('connection-1')
      ..add('marker-in-the-text $typed\n');
    await log.changeNote(comment: 'marker-in-the-comment');
    await log.close();
    final files = encryptedIn(dir).listSync().whereType<File>().toList();
    expect(files, hasLength(3), reason: 'the key, the text, and what is known about it');
    for (final file in files) {
      final bytes = latin1.decode(file.readAsBytesSync()) + file.path;
      for (final word in ['marker', 'web.example', 'connection-1', 'ops@', typed]) {
        expect(bytes.contains(word), isFalse, reason: file.path);
      }
    }
    final saved = (await logs.saved()).single;
    expect(
      (saved.address, saved.hostId, saved.note),
      ('ops@web.example.com', 'web', (bookmarked: false, comment: 'marker-in-the-comment')),
    );
    expect((await logs.read(saved)).text, 'marker-in-the-text ********\n');
  });

  test('two sessions that open in the same second keep their own logs', () async {
    final (logs, _) = await newLogs();
    await Future.wait([
      for (final text in ['first', 'second'])
        logs.start(label: 'ops@web', at: at).then((log) {
          log.add(text);
          return log.close();
        }),
    ]);
    expect(await textsIn(logs), {'first', 'second'});
  });

  test('a session that showed nothing leaves no log', () async {
    final (logs, dir) = await newLogs();
    final silent = await logs.start(label: 'ops@down');
    expect(await logs.saved(), hasLength(1), reason: 'it may still show something');
    await silent.close();
    expect(await logs.saved(), isEmpty);
    expect(encryptedIn(dir).listSync(), hasLength(1), reason: 'only the key');
  });

  test('the list has the newest first, and a log being written says so', () async {
    final (logs, _) = await newLogs();
    await saveLog(logs, 'ops@web:2222', at, 'text');
    final open = await logs.start(label: 'COM3', at: at.add(const Duration(days: 1)));
    open.add('text');
    expect(
      [for (final log in await logs.saved()) (log.address, log.startedAt, log.recording)],
      [('COM3', at.add(const Duration(days: 1)), true), ('ops@web:2222', at, false)],
    );
    expect(await textsIn(logs), {'text'});
    await open.close();
    expect((await logs.saved()).any((log) => log.recording), isFalse);
  });

  group('while the vault is locked', () {
    test('an open session goes on in its log, and no other log can be read', () async {
      final (logs, _, vault) = await withVault([]);
      final earlier = await saveLog(logs, 'ops@web', at, 'earlier');
      final log = await logs.start(label: 'ops@db');
      log.add('before, ');
      vault.lock();
      log
        ..add('during')
        ..addConnection('second-connection');
      await expectLater(logs.saved(), throwsStateError);
      await expectLater(logs.read(earlier), throwsStateError);
      await expectLater(logs.start(label: 'ops@db'), throwsStateError);
      await log.close();
      await vault.unlock(password);
      final saved = (await logs.saved()).first;
      expect((await logs.read(saved)).text, 'before, during');
      expect(saved.connections, ['second-connection']);
    });

    test('nothing is lost of a log that ends after the next unlock either', () async {
      final (logs, _, vault) = await withVault([]);
      final log = await logs.start(label: 'ops@db');
      vault.lock();
      log.add('one ');
      await vault.unlock(password);
      log.add('two');
      await log.close();
      expect(await onlyTextIn(logs), 'one two');
    });
  });

  test('logs open again in another run of the app, also after a new master password', () async {
    final (logs, dir, vault) = await withVault([]);
    await saveLog(logs, 'ops@web', at, 'kept');
    final changed = testSecret(), kdf = vault.crypto.newKdfParams();
    final keys = await vault.crypto.deriveKeys(changed, kdf);
    await vault.replaceWrap(kdf: kdf, wrapPw: vault.wrapWith(keys.keyEncryptionKey));
    keys.dispose();
    logs.dispose();
    vault.dispose();

    final again = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
    await again.load();
    final reopened = logsIn(dir, again);
    await again.unlock(changed);
    expect(await onlyTextIn(reopened), 'kept');
  });

  group('writing', () {
    late VaultCrypto crypto;
    setUpAll(() async => crypto = await VaultCrypto.load());

    testWidgets('waits for more text for a second at most, and not at all for a lot of it', (tester) async {
      final writer = _Chunks();
      final log = _recorder(writer);
      for (var i = 0; i < 25; i++) {
        log.add('$i ');
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(writer.chunks, hasLength(2));
      log.add('x' * largestLogChunk);
      await tester.pump();
      expect(writer.chunks, hasLength(3));
      await log.close();
      expect(utf8.decode(writer.chunks.expand((chunk) => chunk).toList()), startsWith('0 1 2 '));
    });

    test('a disk that is full for a while costs only the text of that time', () async {
      final dir = await Directory.systemTemp.createTemp('tildeck-log-file');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/a.log'), key = crypto.newLogKey();
      final disk = _FillingDisk(await file.open(mode: FileMode.write));
      final writer = await LogWriter.create(_Opens(disk), crypto, key, 'a');
      final log = _recorder(writer);
      Future<void> show(String text) {
        log.add(text);
        return log.flush();
      }

      await show('before ');
      disk.full = true;
      await show('lost');
      disk.full = false;
      await show('after');
      await log.close();
      expect(utf8.decode((await openEndOfLogFile(file, crypto, key, 'a', atLeast: 100)).text), 'before after');
    });
  });

  group('a log file', () {
    late VaultCrypto crypto;
    late Directory dir;
    late File file;
    late SecureKey key;

    setUp(() async {
      crypto = await VaultCrypto.load();
      dir = await Directory.systemTemp.createTemp('tildeck-log-file');
      file = File('${dir.path}/a.log');
      key = crypto.newLogKey();
    });
    tearDown(() => dir.delete(recursive: true));

    Future<void> write(List<String> pieces, {String id = 'a'}) async {
      final writer = await LogWriter.create(file, crypto, key, id);
      for (final piece in pieces) {
        await writer.add(utf8.encode(piece));
      }
      await writer.close();
    }

    Future<(String, bool)> read({String id = 'a'}) async {
      final (:text, cut: _, :damaged) = await openEndOfLogFile(file, crypto, key, id, atLeast: 1 << 20);
      final streamed = BytesBuilder();
      var failed = false;
      await openLogFile(file, crypto, key, id)
          .listen(streamed.add, onError: (Object e) => failed = e is DamagedLog, cancelOnError: true)
          .asFuture<void>()
          .onError<DamagedLog>((_, _) => failed = true);
      expect(
        (utf8.decode(streamed.takeBytes()), failed),
        (utf8.decode(text), damaged),
        reason: 'both ways to read say the same',
      );
      return (utf8.decode(text), damaged);
    }

    test('cut off at any byte, as by a crash, keeps every chunk before it', () async {
      await write(['one ', 'two ', 'three']);
      final whole = file.readAsBytesSync();
      final sizes = [
        for (final text in ['one ', 'two ', 'three']) 4 + 24 + 16 + text.length,
      ];
      for (var length = 0; length < whole.length; length++) {
        file.writeAsBytesSync(whole.sublist(0, length));
        final text = length < sizes[0]
            ? ''
            : length < sizes[0] + sizes[1]
            ? 'one '
            : 'one two ';
        expect(await read(), (text, false), reason: 'at $length');
      }
    });

    test('damaged in the middle or filled with zeros at the end keeps what comes before, and says so', () async {
      await write(['one ', 'two ', 'three']);
      final whole = file.readAsBytesSync();
      const second = 4 + 24 + 16 + 4;
      for (final (name, at) in [('text', second + 40), ('nonce', second + 10), ('length', second + 3)]) {
        file.writeAsBytesSync([...whole]..[at] ^= 1);
        expect(await read(), ('one ', true), reason: name);
      }
      file.writeAsBytesSync([...whole, ...List.filled(4096, 0)]);
      expect(await read(), ('one two three', true));
    });

    test('does not open with chunks swapped, left out, repeated, or taken from another log', () async {
      await write(['aaaa', 'bbbb', 'cccc']);
      final whole = file.readAsBytesSync();
      final size = whole.length ~/ 3;
      List<int> chunk(int i) => whole.sublist(i * size, (i + 1) * size);
      for (final (order, text) in [
        ([1, 0, 2], ''),
        ([0, 2], 'aaaa'),
        ([0, 0, 1, 2], 'aaaa'),
      ]) {
        file.writeAsBytesSync([for (final i in order) ...chunk(i)]);
        expect(await read(), (text, true));
      }
      file.writeAsBytesSync(whole);
      expect(await read(id: 'b'), ('', true));
      key = crypto.newLogKey();
      expect(await read(), ('', true));
    });
  });

  test('the keys and what is known about a log open only in their own place', () async {
    final crypto = await VaultCrypto.load();
    final vaultKey = crypto.newVaultKey(), logsKey = crypto.newLogKey(), logKey = crypto.newLogKey();
    final info = utf8.encode('{}');
    final wrappedAll = crypto.wrapLogsKey(vaultKey, logsKey, 'vault'),
        wrapped = crypto.wrapLogKey(logsKey, logKey, 'a');
    final sealed = crypto.sealLogInfo(logKey, 'a', info);
    expect(crypto.unwrapLogsKey(vaultKey, wrappedAll, 'vault').extractBytes(), logsKey.extractBytes());
    expect(crypto.unwrapLogKey(logsKey, wrapped, 'a').extractBytes(), logKey.extractBytes());
    expect(crypto.openLogInfo(logKey, 'a', sealed), info);
    for (final wrong in [
      () => crypto.unwrapLogsKey(vaultKey, wrappedAll, 'other'),
      () => crypto.unwrapLogsKey(logsKey, wrappedAll, 'vault'),
      () => crypto.unwrapLogKey(logsKey, wrapped, 'b'),
      () => crypto.unwrapLogKey(vaultKey, wrapped, 'a'),
      () => crypto.openLogInfo(logKey, 'b', sealed),
      () => crypto.openLogInfo(logsKey, 'a', sealed),
      () => crypto.openLogChunk(logKey, 'a', 0, sealed),
    ]) {
      expect(wrong, throwsA(isA<DecryptionFailed>()));
    }
  });

  group('after a crash', () {
    test('a log is there up to its last text, and halves of files are gone', () async {
      final (logs, dir, vault) = await withVault([]);
      final log = await logs.start(label: 'ops@web', at: at);
      log.add('shown');
      await log.flush();
      final silent = await logs.start(label: 'ops@db', at: at);
      final crashed = await Directory('${dir.path}/crashed').create();
      for (final file in encryptedIn(dir).listSync().whereType<File>()) {
        file.copySync('${crashed.path}/${file.uri.pathSegments.last}');
      }
      final lost = VaultCrypto.newId();
      File('${crashed.path}/$lost.log').writeAsStringSync('its key is gone');
      File('${crashed.path}/$lost.json.tmp').writeAsStringSync('half');
      await log.close();
      await silent.close();
      logs.dispose();

      final again = SessionLogs(vault, folder: () async => crashed, plainFolder: () async => plainIn(dir));
      vault.lock();
      await vault.unlock(password);
      await again.deleteOld();
      final saved = (await again.saved()).single;
      expect((saved.address, saved.recording), ('ops@web', false));
      expect((await again.read(saved)).text, 'shown');
      expect(crashed.listSync(), hasLength(3));
    });
  });

  group('the logs key', () {
    test('survives a vault file that was damaged, once the same vault is back', () async {
      final (logs, dir, vault) = await withVault([]);
      await saveLog(logs, 'ops@web', at, 'kept');
      final file = await vault.resolveFile(), whole = file.readAsStringSync();
      vault.dispose();
      file.writeAsStringSync('{"format":');
      final broken = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
      final after = logsIn(dir, broken);
      await broken.load();
      await broken.setAside();
      await broken.create(testSecret());
      await saveLog(after, 'ops@db', at.add(const Duration(days: 1)), 'of the new vault');
      expect(
        [for (final log in await after.saved()) (log.readable, log.address)],
        [(false, ''), (true, 'ops@db')],
        reason: 'the log of the vault that is gone is kept and shown as unreadable',
      );
      broken.dispose();

      file.writeAsStringSync(whole);
      final back = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
      final again = logsIn(dir, back);
      await back.load();
      await back.unlock(password);
      expect(
        {
          for (final log in await again.saved())
            if (log.readable) (await again.read(log)).text,
        },
        {'kept'},
      );
    });

    test('of a damaged vault is still there when a vault made meanwhile joins it, and both keep their logs', () async {
      final (logs, dir, vault) = await withVault([]);
      await saveLog(logs, 'ops@web', at, 'before');
      final file = await vault.resolveFile(), copy = File('${dir.path}/account.json');
      file.copySync(copy.path);
      vault.dispose();
      final account = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => copy);
      await account.load();
      await account.unlock(password);
      file.writeAsStringSync('{"format":');
      final restored = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
      final after = logsIn(dir, restored);
      await restored.load();
      await restored.setAside();
      await restored.create(testSecret());
      await saveLog(after, 'ops@web', at, 'meanwhile');

      await joinAccount(restored, account, password);
      await saveLog(after, 'ops@web', at, 'after');
      expect(await textsIn(after), {'before', 'meanwhile', 'after'});
      restored.lock();
      await restored.unlock(password);
      expect(await textsIn(after), {'before', 'meanwhile', 'after'});

      final last = await newVault([], password: password);
      await joinAccount(restored, last, password);
      expect(await textsIn(after), {'before', 'meanwhile', 'after'}, reason: 'moved on together');
    });

    test('that is damaged is put aside, and its logs stay until the user deletes them', () async {
      final (logs, dir, vault) = await withVault([], keepDays: () async => 7);
      await saveLog(logs, 'ops@web', at, 'text');
      final key = encryptedIn(dir).listSync().whereType<File>().firstWhere((file) => file.path.contains('key-'));
      key.writeAsStringSync('{"v":1,"key":');
      vault.lock();
      await vault.unlock(password);
      final log = await logs.start(label: 'ops@db');
      log.add('goes on');
      await log.close();
      await logs.deleteOld();
      final saved = await logs.saved();
      expect(saved.where((log) => log.readable), hasLength(1));
      final unreadable = saved.singleWhere((log) => !log.readable);
      expect(encryptedIn(dir).listSync().where((file) => file.path.contains('key-')), hasLength(2));
      await expectLater(logs.changeNote(unreadable, bookmarked: true), throwsA(anything));
      expect(await logs.delete([unreadable]), 0);
      expect(await logs.saved(), hasLength(1));
    });
  });

  group('keeping', () {
    test('deletes logs by their last output, but not a bookmarked one or one that is being written', () async {
      int? days;
      final (logs, _, _) = await withVault([], keepDays: () async => days);
      final now = DateTime.now(), old = now.subtract(const Duration(days: 40));
      await saveLog(logs, 'old', old, 'text');
      await saveLog(logs, 'long', old, 'text', until: now.subtract(const Duration(days: 2)));
      final kept = await saveLog(logs, 'kept', old, 'text');
      expect(await logs.changeNote(kept, bookmarked: true, comment: 'the outage'), (
        bookmarked: true,
        comment: 'the outage',
      ));
      final open = await logs.start(label: 'open', at: old);

      await logs.deleteOld();
      expect(await logs.saved(), hasLength(4));
      days = 30;
      await logs.deleteOld();
      final left = await logs.saved();
      expect({for (final log in left) log.address}, {'long', 'kept', 'open'});
      expect(left.singleWhere((log) => log.address == 'kept').note, (bookmarked: true, comment: 'the outage'));
      expect(await logs.delete(left), 1, reason: 'the open one stays');
      await open.close();
    });

    test('a note that cannot be saved is not taken over, and one of a deleted log is refused', () async {
      final (logs, dir) = await newLogs();
      final open = await logs.start(label: 'ops@web')
        ..add('text');
      final saved = (await logs.saved()).single;
      final inTheWay = await Directory('${encryptedIn(dir).path}/${saved.id}.json.tmp').create();
      await expectLater(logs.changeNote(saved, bookmarked: true), throwsA(isA<FileSystemException>()));
      expect((await logs.noteOf(saved)), noLogNote);
      await inTheWay.delete();
      await open.close();
      expect(await logs.delete([saved]), 0);
      await expectLater(logs.changeNote(saved, bookmarked: true), throwsA(isA<FileSystemException>()));
      expect(await logs.saved(), isEmpty);
    });
  });

  test('the first session after an unlock is recorded also while the halves of a crash are cleaned up', () async {
    final (first, dir, vault) = await withVault([]);
    first.dispose();
    final keyIsHalfWritten = Completer<void>();
    var held = false;
    final logs = SessionLogs(
      vault,
      folder: () async {
        if (!held) {
          held = true;
          await keyIsHalfWritten.future;
        }
        return encryptedIn(dir);
      },
      plainFolder: () async => plainIn(dir),
    );
    vault.lock();
    await vault.unlock(password);
    final log = await IOOverrides.runZoned(
      () => logs.start(label: 'ops@web'),
      createFile: (path) {
        final file = Zone.root.run(() => File(path));
        return !path.contains('key-') || !path.endsWith('.tmp')
            ? file
            : _RenamedLater(file, () async {
                keyIsHalfWritten.complete();
                await logs.deleteOld();
              });
      },
    );
    log.add('recorded');
    await log.close();
    expect(await textsIn(logs), {'recorded'});
  });

  group('erasing', () {
    test('deletes every log and what is open, and a log of the next vault starts afresh', () async {
      final (logs, dir, vault) = await withVault([]);
      await saveLog(logs, 'ops@web', at, 'text');
      final open = await logs.start(label: 'ops@db')
        ..add('text');
      await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain', connections: ['c'], note: '{}');
      final mine = await savePlainLog(dir, 'notes.txt', 'mine');
      await vault.erase();
      await vault.create(testSecret());
      expect(encryptedIn(dir).listSync(), isEmpty);
      expect(plainIn(dir).listSync(recursive: true).whereType<File>().map((file) => file.path), [mine.path]);
      open.add('more');
      await open.close();
      expect(await logs.saved(), isEmpty);
      await saveLog(logs, 'ops@web', at, 'new');
      expect(await textsIn(logs), {'new'});
    });

    test('that could not delete a file is finished before there is a new vault, or there is none', () async {
      final (logs, dir, vault) = await withVault([]);
      final log = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
      logs.dispose();
      final stuck = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async => _OnlyFile(_Undeletable(log), plainIn(dir)),
      );
      await vault.erase();
      await expectLater(vault.create(testSecret()), throwsA(isA<FileSystemException>()));
      expect((vault.status, log.existsSync()), (VaultStatus.missing, true));
      stuck.dispose();
      logsIn(dir, vault);
      await vault.create(testSecret());
      expect(log.existsSync(), isFalse);
      expect(encryptedIn(dir).listSync(), isEmpty);
    });

    test('that could not delete a log still deletes the comment of one that is gone', () async {
      final (logs, dir, vault) = await withVault([]);
      final log = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain', note: '{"comment":"mine"}');
      final leftover = await savePlainLog(dir, 'notes/2026-10-01 09-00-00 ops@gone.log', '{"comment":"left"}');
      logs.dispose();
      final stuck = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async => _OnlyFile(_Undeletable(log), plainIn(dir)),
      );
      addTearDown(stuck.dispose);
      await vault.erase();
      await untilTrue(() => !leftover.existsSync());
      expect(File('${plainIn(dir).path}/notes/2026-10-02 09-00-00 ops@old.log').existsSync(), isTrue);
      expect(File('${encryptedIn(dir).path}/erasing-plain-logs').existsSync(), isTrue);
    });

    test('deletes the logs also when nothing can be written about it', () async {
      final (logs, dir, vault) = await withVault([]);
      await saveLog(logs, 'ops@web', at, 'text');
      final plain = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
      for (final marker in ['erasing', 'erasing-plain-logs']) {
        await Directory('${encryptedIn(dir).path}/$marker').create();
      }
      await vault.erase();
      await vault.create(testSecret());
      expect(encryptedIn(dir).listSync().whereType<File>(), isEmpty);
      expect(plain.existsSync(), isFalse);
    });
  });

  test('erasing a vault leaves the plain logs of a vault that was damaged before it', () async {
    final (first, dir, vault) = await withVault([]);
    first.dispose();
    final old = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
    await (await vault.resolveFile()).writeAsString('{"format":');
    final next = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
    final logs = SessionLogs(
      next,
      folder: () async => encryptedIn(dir),
      plainFolder: () async => plainIn(dir),
      plainLogsEndWithVault: false,
    );
    await next.load();
    await next.setAside();
    await next.create(password);
    await saveLog(logs, 'ops@web', at, 'text');
    await next.erase();
    await next.create(password);
    expect(old.existsSync(), isTrue);
    next.lock();
    await next.unlock(password);
    await logs.deleteOld();
    expect(await logs.saved(), isEmpty);
    expect(old.existsSync(), isTrue);
  });

  test('an erase that was not finished goes on when the app starts again', () async {
    final (first, dir, vault) = await withVault([]);
    first.dispose();
    final plain = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
    final stuck = SessionLogs(
      vault,
      folder: () async => encryptedIn(dir),
      plainFolder: () async => _OnlyFile(_Undeletable(plain), plainIn(dir)),
    );
    await vault.erase();
    await untilTrue(() => File('${encryptedIn(dir).path}/erasing-plain-logs').existsSync());
    stuck.dispose();
    final restarted = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
    logsIn(dir, restarted);
    await restarted.load();
    await untilTrue(() => !plain.existsSync());
    await untilTrue(() => encryptedIn(dir).listSync().isEmpty);
  });

  test('an erase that ended by leaving the plain logs alone does not delete them at the next start', () async {
    final dir = await Directory.systemTemp.createTemp('tildeck-logs');
    addTearDown(() => dir.delete(recursive: true));
    final plain = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
    final unfinished = File('${encryptedIn(dir).path}/erasing-plain-logs');
    await unfinished.create(recursive: true);
    await File('${encryptedIn(dir).path}/plain-logs-of-a-former-vault').create();
    final restarted = PersonalVault(
      crypto: VaultCrypto.load(),
      resolveFile: () async => File('${dir.path}/vault.json'),
    );
    logsIn(dir, restarted);
    await restarted.load();
    await untilTrue(() => !unfinished.existsSync());
    expect(plain.existsSync(), isTrue);
  });

  test('a documents folder that is away is not taken for one without logs', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final dir = await Directory.systemTemp.createTemp('tildeck-logs');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => dir.path);
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    expect(await PlainLog.allIn(await plainLogsDirectory()), isEmpty);
    await dir.delete();
    await expectLater(plainLogsDirectory(), throwsA(isA<FileSystemException>()));
  });

  group('a computer whose documents folder cannot be reached', () {
    const name = '2026-10-02 09-00-00 ops@web.log';

    Future<(SessionLogs, Directory, void Function() found)> unreachable(PersonalVault vault) async {
      final (logs, dir) = await newLogs(vault: vault);
      logs.dispose();
      var reachable = false;
      final these = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async =>
            reachable ? plainIn(dir) : throw MissingPlatformDirectoryException('no documents folder'),
        plainLogsEndWithVault: false,
      );
      return (these, dir, () => reachable = true);
    }

    Future<void> staysOutside(SessionLogs logs, PersonalVault vault, File plain) async {
      vault.lock();
      await vault.unlock(password);
      await logs.deleteOld();
      expect(await logs.saved(), isEmpty);
      expect(plain.existsSync(), isTrue);
    }

    test('gets a vault, and plain logs that turn up later stay out of it', () async {
      final dir = await Directory.systemTemp.createTemp('tildeck-hosts');
      addTearDown(() => dir.delete(recursive: true));
      final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await vault.load();
      final (logs, home, found) = await unreachable(vault);
      final plain = await savePlainLog(home, name, 'plain');
      await vault.create(password);
      found();
      await staysOutside(logs, vault, plain);
    });

    test('can be erased, takes the next vault, and records its sessions', () async {
      final vault = await newVault([], password: password);
      final (logs, home, found) = await unreachable(vault);
      final plain = await savePlainLog(home, name, 'plain');
      await saveLog(logs, 'ops@web', at, 'text');
      await vault.erase();
      await vault.create(password);
      found();
      await staysOutside(logs, vault, plain);
      final log = await logs.start(label: 'ops@web')
        ..add('new');
      await log.close();
      expect(await textsIn(logs), {'new'});
    });

    test('that turns to the vault of an account goes on recording', () async {
      final vault = await newVault([], password: password);
      final (logs, home, found) = await unreachable(vault);
      final plain = await savePlainLog(home, name, 'plain');
      final account = await newVault([], password: password);
      await joinAccount(vault, account, password, bringEntries: false);
      final log = await logs.start(label: 'ops@web')
        ..add('new');
      await log.close();
      expect(await textsIn(logs), {'new'});
      await logs.delete(await logs.saved());
      found();
      await staysOutside(logs, vault, plain);
    });
  });

  group('another vault on this device', () {
    test('that takes the entries takes the logs too, with their hosts and connections under new ids', () async {
      final mine = sampleHost('web'),
          connection = ConnectionLogEntry(
            id: 'c1',
            hostId: 'web',
            label: 'ops@web.example.com',
            startedAt: at.toUtc(),
            protocol: ConnectionProtocol.ssh,
          );
      final (logs, dir, vault) = await withVault([mine, connection]);
      final log = await saveLog(logs, 'ops@web.example.com', at, 'text', hostId: 'web', connection: 'c1');
      final open = await logs.start(label: 'ops@web.example.com', hostId: 'web')
        ..add('open');
      final accountPassword = testSecret();
      final account = await newVault([
        HostEntry.fromJson('same-host', mine.dataJson()),
        ConnectionLogEntry(id: 'c1', label: 'taken', startedAt: at.toUtc()),
      ], password: accountPassword);
      await joinAccount(vault, account, accountPassword);
      open.addConnection('after');
      await open.close();

      final owners = LogOwners(vault);
      Future<void> check(SessionLogs logs) async {
        final saved = await logs.saved();
        expect(saved, hasLength(2));
        for (final one in saved) {
          expect(owners.hostOf(one)?.host.id, 'same-host');
        }
        final moved = saved.singleWhere((one) => one.id == log.id);
        expect(vault.entry<ConnectionLogEntry>(moved.connections.single)?.label, 'ops@web.example.com');
        expect((await logs.read(moved)).text, 'text');
      }

      await check(logs);
      expect(encryptedIn(dir).listSync().where((file) => file.path.contains('key-')), hasLength(1));
      await logs.changeNote(log, bookmarked: true);
      vault.lock();
      await vault.unlock(accountPassword);
      await check(logs);

      final thirdPassword = testSecret();
      final third = await newVault([HostEntry.fromJson('third-host', mine.dataJson())], password: thirdPassword);
      await joinAccount(vault, third, thirdPassword);
      for (final one in await logs.saved()) {
        expect(owners.hostOf(one)?.host.id, 'third-host', reason: 'moved twice');
      }
    });

    test('that replaces this one deletes the logs', () async {
      final (logs, dir, vault) = await withVault([sampleHost('web')]);
      await saveLog(logs, 'ops@web', at, 'text');
      final accountPassword = testSecret();
      final account = await newVault([], password: accountPassword);
      await joinAccount(vault, account, accountPassword, bringEntries: false);
      final log = await logs.start(label: 'ops@new')
        ..add('new');
      await log.close();
      expect(await textsIn(logs), {'new'});
      expect(encryptedIn(dir).listSync(), hasLength(3));
    });

    for (final marked in [true, false]) {
      test(
        'that replaces this one goes on recording also when a plain log cannot be deleted${marked ? '' : ', nor the erase be marked'}',
        () async {
          final (first, dir, vault) = await withVault([]);
          first.dispose();
          if (!marked) await Directory('${encryptedIn(dir).path}/erasing').create(recursive: true);
          final plain = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
          final logs = SessionLogs(
            vault,
            folder: () async => encryptedIn(dir),
            plainFolder: () async => _OnlyFile(_Undeletable(plain), plainIn(dir)),
          );
          final account = await newVault([], password: password);
          await joinAccount(vault, account, password, bringEntries: false);
          for (final text in ['one', 'two']) {
            final log = await logs.start(label: 'ops@web')
              ..add(text);
            await log.close();
          }
          vault.lock();
          await vault.unlock(password);
          await logs.deleteOld();
          expect(await textsIn(logs), {'one', 'two'}, reason: 'the erased log does not enter the vault either');
          expect(plain.existsSync(), isTrue);
          logs.dispose();
          final after = logsIn(dir, vault);
          vault.lock();
          await vault.unlock(password);
          await after.deleteOld();
          expect(plain.existsSync(), isFalse);
          expect(await textsIn(after), {'one', 'two'});
        },
      );
    }

    test('that replaces this one goes on recording while a plain log is stuck', () async {
      final (first, dir, vault) = await withVault([]);
      first.dispose();
      final plain = await savePlainLog(dir, '2026-10-02 09-00-00 ops@old.log', 'plain');
      final logs = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async => _OnlyFile(_NeverDeleted(plain), plainIn(dir)),
      );
      final account = await newVault([], password: password);
      await joinAccount(vault, account, password, bringEntries: false);
      final log = await logs.start(label: 'ops@web')
        ..add('new');
      await log.close();
      expect(await textsIn(logs), {'new'});
    });

    test('that was left and is entered again gives its new logs to the host they are of', () async {
      final (logs, _, vault) = await withVault([sampleHost('web')]);
      final before = await saveLog(logs, 'ops@web', at, 'before', hostId: 'web');
      final former = await _copyOf(vault, password);
      await joinAccount(vault, await newVault([], password: password), password);
      await vault.put(sampleHost('web', name: 'Renamed'));
      await joinAccount(vault, former, password);
      expect(vault.hosts, hasLength(2));
      final now = await saveLog(logs, 'ops@web', at.add(const Duration(hours: 1)), 'now', hostId: 'web');
      for (final log in await logs.saved()) {
        expect(LogOwners(vault).hostOf(log)?.host.id, 'web', reason: log.id == now.id ? 'new' : 'old');
      }
      expect((await logs.saved()).map((log) => log.id), [now.id, before.id]);
    });

    test('tells the open pages once the logs are gone', () async {
      final (logs, dir, vault) = await withVault([]);
      await saveLog(logs, 'ops@web', at, 'text');
      int? left;
      logs.addListener(() => left = logFilesIn(dir).length);
      final account = await newVault([], password: password);
      await joinAccount(vault, account, password, bringEntries: false);
      await untilTrue(() => left == 0);
    });

    test('keeps the logs of the sessions after one that opened at the very moment of the change', () async {
      final (first, dir, vault) = await withVault([]);
      first.dispose();
      Completer<void>? held;
      final logs = SessionLogs(
        vault,
        folder: () async {
          await held?.future;
          return encryptedIn(dir);
        },
        plainFolder: () async => plainIn(dir),
      );
      final account = await newVault([], password: password);
      final beforeStart = held = Completer<void>();
      final starting = logs.start(label: 'ops@web');
      await pumpEventQueue();
      final beforeErasing = held = Completer<void>();
      await joinAccount(vault, account, password, bringEntries: false);
      held = null;
      beforeStart.complete();
      await starting;
      beforeErasing.complete();
      final next = await logs.start(label: 'ops@web')
        ..add('next');
      await next.close();
      vault.lock();
      await vault.unlock(password);
      expect(await textsIn(logs), {'next'});
    });

    test('that could not be written leaves the logs as they were', () async {
      final (logs, _, vault) = await withVault([sampleHost('web')]);
      await saveLog(logs, 'ops@web', at, 'text', hostId: 'web');
      final accountPassword = testSecret();
      final account = await newVault([], password: accountPassword);
      final inTheWay = await Directory('${(await vault.resolveFile()).path}.$pid.tmp').create();
      await expectLater(joinAccount(vault, account, accountPassword), throwsA(isA<FileSystemException>()));
      expect(await textsIn(logs), {'text'});
      await inTheWay.delete();
      await joinAccount(vault, account, accountPassword);
      expect(await textsIn(logs), {'text'});
    });
  });

  test('the text search finds a word across the chunks a log is written in, in any case', () async {
    final (logs, _) = await newLogs();
    const piece = largestLogChunk;
    await saveLog(logs, 'far', at, '${'x' * (piece - 20)}\nkernel: Out Of Memory: killed\n${'y' * piece}');
    await saveLog(logs, 'other', at, 'all is well');
    await saveLog(logs, 'emoji', at, '${'\u{1F600}' * 200}out of memory${'\u{1F600}' * 200}');
    final found = await logs.containing('out of memory', await logs.saved()).toList();
    final lines = {for (final (log, line) in found) log.address: line};
    expect(lines.keys, {'far', 'emoji'});
    expect(lines['far'], 'kernel: Out Of Memory: killed');
    expect(lines['emoji'], contains('out of memory'));
    expect(await logs.containing('  ', await logs.saved()).toList(), isEmpty);
  });

  test('a very long log is shown from its end, in lines a screen can draw, and copied in full', () async {
    final (logs, _) = await newLogs();
    final long = '${'line of text\n' * (SessionLogs.shownAtMost ~/ 12)}the end';
    final oneLine = '\u{1F600}' * (SessionLogs.shownAtMost ~/ 3);
    await saveLog(logs, 'short', at, 'one\ntwo\n');
    await saveLog(logs, 'wide', at, 'z' * 5000);
    await saveLog(logs, 'long', at, long);
    await saveLog(logs, 'progress', at, '$oneLine\n\$ ');
    final all = {for (final log in await logs.saved()) log.address: log};
    final saved = {for (final MapEntry(:key, :value) in all.entries) key: await logs.read(value)};
    expect(saved['short'], (text: 'one\ntwo\n', cut: false, onlySynced: false, damaged: false));
    expect(saved['wide']!.text.split('\n').map((line) => line.length), [2000, 2000, 1000]);
    expect(saved['long']!.cut, isTrue);
    expect(saved['long']!.text, startsWith('line of text\n'));
    expect(saved['long']!.text, endsWith('the end'));
    expect(await utf8.decodeStream(logs.copyOf(all['long']!)) == long, isTrue);
    expect(saved['progress']!.text.length, greaterThan(1 << 20), reason: 'the end is one line');
    expect(saved['progress']!.text, startsWith('\u{1F600}'));
  });

  group('logs from before, in plain text,', () {
    const name = '2026-10-02 09-00-00 ops@web.example.com_2222.log';

    ConnectionLogEntry connection(
      String id,
      DateTime started, {
      String? hostId = 'web',
      Duration? ended,
      bool failed = false,
    }) => ConnectionLogEntry(
      id: id,
      hostId: hostId,
      label: 'ops@web.example.com:2222',
      startedAt: started.toUtc(),
      endedAt: ended == null ? null : started.add(ended).toUtc(),
      failed: failed,
      protocol: ConnectionProtocol.ssh,
    );

    Future<void> unlockAgain(SessionLogs logs, PersonalVault vault) async {
      vault.lock();
      await vault.unlock(password);
      await logs.deleteOld();
    }

    test('are encrypted at the next unlock with all that was known about them, and then deleted', () async {
      final again = connection('2', at.add(const Duration(minutes: 3)));
      final (logs, dir, vault) = await withVault([
        sampleHost('web'),
        connection('1', at.add(const Duration(seconds: 2))),
        again,
        connection('3', at.add(const Duration(minutes: 4)), ended: Duration.zero, failed: true),
        connection('4', at.add(const Duration(hours: 2))),
      ]);
      final until = at.add(const Duration(minutes: 9));
      final text = 'uptime\n${'\u{1F600} load average\n' * 20000}';
      await savePlainLog(
        dir,
        name,
        text,
        until: until,
        connections: ['2'],
        note: '{"bookmarked":true,"comment":"mine"}',
      );
      await savePlainLog(dir, name.replaceFirst('.log', ' (2).log'), 'no list of connections', until: until);
      await savePlainLog(dir, '2026-10-01 08-00-00 root@10.0.0.9.log', 'unknown', note: '{"bookm');
      await savePlainLog(dir, '2026-10-01 07-00-00 ops@web.example.com.log', 'by address');
      await savePlainLog(dir, '2026-10-01 06-00-00 ops@silent.log', '');
      final mine = [
        await savePlainLog(dir, 'notes.txt', 'mine'),
        await savePlainLog(dir, '2026-10-02 notes.log', 'mine'),
      ];
      await unlockAgain(logs, vault);

      expect(
        {for (final file in plainIn(dir).listSync(recursive: true).whereType<File>()) file.path},
        {for (final file in mine) file.path},
      );
      final saved = await logs.saved();
      expect(saved, hasLength(4));
      final owners = LogOwners(vault);
      SavedLog having(bool Function(SavedLog log) test) => saved.singleWhere(test);
      final listed = having((log) => log.note.comment == 'mine');
      expect(
        (listed.address, listed.startedAt, listed.writtenAt, listed.note.bookmarked),
        ('ops@web.example.com:2222', at, until, true),
      );
      expect(listed.connections, ['2']);
      expect(await utf8.decodeStream(logs.copyOf(listed)) == text, isTrue);
      expect(owners.hostOf(listed)?.host.id, 'web');
      expect(owners.logOf(again, saved)?.id, isNotNull);
      final unlisted = having((log) => log.connections.length == 2);
      expect(unlisted.connections.toSet(), {'1', '2'}, reason: 'the ones that opened while it was written');
      final unknown = having((log) => log.address == 'root@10.0.0.9');
      expect((owners.hostOf(unknown), unknown.note.bookmarked), (null, true), reason: 'its note was damaged');
      expect(owners.hostOf(having((log) => log.address == 'ops@web.example.com'))?.host.id, 'web');
    });

    test('stay as they are when the encrypted copy is not the same, and are tried again', () async {
      final (logs, dir, vault) = await withVault([]);
      final log = await savePlainLog(dir, name, 'text');
      logs.dispose();
      final wrong = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async => _OnlyFile(_ReadsWrong(log), plainIn(dir)),
      );
      await unlockAgain(wrong, vault);
      wrong.dispose();
      expect(log.readAsStringSync(), 'text');
      final again = logsIn(dir, vault);
      expect(await again.saved(), isEmpty);
      await unlockAgain(again, vault);
      expect(await onlyTextIn(again), 'text');
      expect(log.existsSync(), isFalse);
    });

    test('whose comment cannot be read now are tried again, and an interrupted copy is not kept', () async {
      final (logs, dir, vault) = await withVault([]);
      final log = await savePlainLog(dir, name, 'text');
      final inTheWay = await Directory('${plainIn(dir).path}/notes/$name').create(recursive: true);
      await unlockAgain(logs, vault);
      expect(log.existsSync(), isTrue);
      expect(await logs.saved(), isEmpty);
      await inTheWay.delete();
      await savePlainLog(dir, name, 'text', note: '{"bookmarked":true,"comment":"mine"}');
      await unlockAgain(logs, vault);
      expect((await logs.saved()).single.note.comment, 'mine');
      expect(log.existsSync(), isFalse);
    });

    for (final (event, happen) in <(String, Future<void> Function(SessionLogs, PersonalVault))>[
      ('the next unlock', unlockAgain),
      ('an erase', (_, vault) => vault.erase()),
    ]) {
      test('that are gone but left a comment behind lose it when $event comes', () async {
        final (logs, dir, vault) = await withVault([]);
        final log = await savePlainLog(dir, name, 'text', connections: ['1'], note: '{"comment":"mine"}');
        final beside = [
          for (final folder in ['connections', 'notes']) File('${plainIn(dir).path}/$folder/$name'),
        ];
        final notOurs = await savePlainLog(dir, 'notes/mine.txt', 'mine');
        await log.delete();
        await happen(logs, vault);
        await untilTrue(() => !beside.any((file) => file.existsSync()));
        expect(notOurs.existsSync(), isTrue);
      });
    }

    test('have no complete copy until it was compared', () async {
      final (logs, dir, vault) = await withVault([]);
      final log = await savePlainLog(dir, name, 'text');
      logs.dispose();
      var infosWhileComparing = -1;
      final comparing = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async => _OnlyFile(
          _OpensLater(log, () {
            infosWhileComparing = encryptedIn(dir).listSync().where((file) => _isInfoFile(file.path)).length;
          }),
          plainIn(dir),
        ),
      );
      await unlockAgain(comparing, vault);
      expect(infosWhileComparing, 0);
      expect(await textsIn(comparing), {'text'});
    });

    test('are counted from the day they were encrypted when old logs are deleted', () async {
      final (logs, dir, vault) = await withVault([], keepDays: () async => 30);
      await savePlainLog(dir, '2024-01-01 09-00-00 ops@web.log', 'old', until: DateTime(2024));
      await unlockAgain(logs, vault);
      expect(await textsIn(logs), {'old'});
    });

    for (final phone in [true, false]) {
      test(
        'never enter the vault that takes the place of a damaged one, on a ${phone ? 'phone' : 'computer'}',
        () async {
          final (logs, dir, vault) = await withVault([]);
          logs.dispose();
          final file = await savePlainLog(dir, name, 'text');
          await (await vault.resolveFile()).writeAsString('{"format":');
          final next = PersonalVault(crypto: VaultCrypto.load(), resolveFile: vault.resolveFile);
          final after = SessionLogs(
            next,
            folder: () async => encryptedIn(dir),
            plainFolder: () async => plainIn(dir),
            plainLogsEndWithVault: phone,
          );
          await next.load();
          await next.setAside();
          await next.create(password);
          await unlockAgain(after, next);
          expect(await after.saved(), isEmpty);
          expect(file.existsSync(), !phone, reason: 'the files in the documents of a computer are the user\'s');
        },
      );
    }

    test('do not enter a vault that was just made', () async {
      final (logs, dir) = await newLogs();
      final file = await savePlainLog(dir, name, 'text');
      final made = await newVault([]);
      final other = logsIn(dir, made);
      await made.putAll([sampleHost('web')]);
      expect(await other.saved(), isEmpty);
      expect(file.existsSync(), isTrue);
      expect(await logs.saved(), isEmpty);
    });

    test('do not keep a session waiting', () async {
      final (logs, dir, vault) = await withVault([]);
      final endless = _Endless(File('${plainIn(dir).path}/$name'));
      final waiting = SessionLogs(
        vault,
        folder: () async => encryptedIn(dir),
        plainFolder: () async => _OnlyFile(endless, plainIn(dir)),
      );
      logs.dispose();
      vault.lock();
      await vault.unlock(password);
      await endless.reading.future;
      final log = await waiting.start(label: 'ops@web')
        ..add('text');
      await log.close();
      expect(await onlyTextIn(waiting), 'text');
      vault.lock();
      endless.piece();
      await endless.stopped.future;
      await vault.unlock(password);
      expect(logFilesIn(dir), hasLength(1), reason: 'the half that was written is gone');
    });
  });
}

bool _isInfoFile(String path) => path.endsWith('.json') && !path.contains('key-');

Future<PersonalVault> _copyOf(PersonalVault vault, String password) async {
  final dir = await Directory.systemTemp.createTemp('tildeck-hosts');
  addTearDown(() => dir.delete(recursive: true));
  final file = await (await vault.resolveFile()).copy('${dir.path}/vault.json');
  final copy = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => file);
  await copy.load();
  expect(await copy.unlock(password), isTrue);
  return copy;
}

SessionLog _recorder(LogWriter writer) => SessionLog(
  writer,
  LogInfo(vaultId: 'vault', label: 'ops@web', startedAt: DateTime(2026)),
  save: (_) async {},
  discard: () async {},
  onClosed: () {},
);

class _Chunks extends Fake implements LogWriter {
  final chunks = <List<int>>[];

  @override
  bool get isEmpty => chunks.isEmpty;

  @override
  Future<void> add(Uint8List text) async => chunks.add(text);

  @override
  Future<void> close({bool flush = false}) async {}
}

class _Opens extends Fake implements File {
  _Opens(this.opened);

  final RandomAccessFile opened;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async => opened;
}

class _FillingDisk extends Fake implements RandomAccessFile {
  _FillingDisk(this._file);

  final RandomAccessFile _file;
  var full = false;

  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer, [int start = 0, int? end]) async {
    if (!full) return _file.writeFrom(buffer, start, end);
    await _file.writeFrom(buffer, start, buffer.length ~/ 2);
    throw const FileSystemException('disk full');
  }

  @override
  Future<RandomAccessFile> setPosition(int position) => _file.setPosition(position);

  @override
  Future<RandomAccessFile> truncate(int length) => _file.truncate(length);

  @override
  Future<void> close() => _file.close();
}

class _RenamedLater extends Fake implements File {
  _RenamedLater(this._file, this._first);

  final File _file;
  final Future<void> Function() _first;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _file.writeAsString(contents, flush: flush);

  @override
  Future<File> rename(String newPath) async {
    await _first();
    return _file.rename(newPath);
  }
}

class _OnlyFile extends Fake implements Directory {
  _OnlyFile(this._file, this._real);

  final File _file;
  final Directory _real;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => Stream.value(_file);
}

class _PlainFile extends Fake implements File {
  _PlainFile(this.real);

  final File real;

  @override
  String get path => real.path;

  @override
  Directory get parent => real.parent;

  @override
  Future<DateTime> lastModified() async => DateTime(2026, 10, 2, 9, 5);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) => real.open(mode: mode);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => real.delete();
}

class _Undeletable extends _PlainFile {
  _Undeletable(super.real);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async => throw const FileSystemException('in use');
}

class _NeverDeleted extends _PlainFile {
  _NeverDeleted(super.real);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => Completer<FileSystemEntity>().future;
}

class _OpensLater extends _PlainFile {
  _OpensLater(super.real, this._opening);

  final void Function() _opening;

  @override
  Stream<List<int>> openRead([int? start, int? end]) => real.openRead(start, end);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) {
    _opening();
    return super.open(mode: mode);
  }
}

class _ReadsWrong extends _PlainFile {
  _ReadsWrong(super.real);

  @override
  Stream<List<int>> openRead([int? start, int? end]) => Stream.value(utf8.encode('tent'));
}

class _Endless extends _PlainFile {
  _Endless(super.real);

  final reading = Completer<void>(), stopped = Completer<void>();
  late final _pieces = StreamController<List<int>>(onListen: reading.complete, onCancel: stopped.complete);

  void piece() => _pieces.add(utf8.encode('text'));

  @override
  Stream<List<int>> openRead([int? start, int? end]) => _pieces.stream;
}
