import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/terminal/log_note.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/terminal/synced_logs.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/take_back.dart';
import 'package:tildeck/vault/vault.dart';

import 'account_support.dart';
import 'fake_sync_server.dart';
import 'log_support.dart';
import 'waits.dart';

const _limit = FakeSyncServer.longestCiphertext;

class LogDevice {
  LogDevice(this.device, {Future<int?> Function()? keepDays}) : home = Directory('${dir.path}/logs-of-${device.name}') {
    logs = logsIn(home, device.vault, keepDays: keepDays)..shareAfterEachSyncOf(device.engine);
    addTearDown(() async {
      await logs.shared;
      logs.dispose();
    });
  }

  final Device device;
  final Directory home;
  late final SessionLogs logs;

  PersonalVault get vault => device.vault;
  String get host => vault.hosts.first.id;

  Future<SavedLog> record(String text, DateTime endedAt, {String? hostId, String? connection, String? label}) async {
    final log = await saveLog(
      logs,
      label ?? 'ops@db.example.com',
      endedAt.subtract(const Duration(minutes: 5)),
      text,
      until: endedAt,
      hostId: hostId ?? host,
      connection: connection,
    );
    await logs.shared;
    return log;
  }

  Future<void> sync() async {
    await device.engine.sync();
    await logs.shared;
    await device.engine.sync();
    await logs.shared;
  }

  Future<List<String>> texts() async => [for (final log in await logs.saved()) (await logs.read(log)).text];

  Future<SavedLog> named(String text) async {
    for (final log in await logs.saved()) {
      if ((await logs.read(log)).text == text) return log;
    }
    fail('no log with "$text"');
  }

  Future<void> unlockAgain() async {
    vault.lock();
    expect(await vault.unlock(password), isTrue);
    await sync();
  }

  bool get allSent => vault.dirtyRecords.isEmpty && device.engine.problem == null;
}

class _ReadLater extends Fake implements File {
  _ReadLater(this._file, this._first);

  final File _file;
  final Future<void> Function() _first;

  @override
  String get path => _file.path;
  @override
  Directory get parent => _file.parent;
  @override
  Future<FileStat> stat() => _file.stat();
  @override
  Future<bool> exists() => _file.exists();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    if (mode == FileMode.read) await _first();
    return _file.open(mode: mode);
  }

  @override
  Future<Uint8List> readAsBytes() async {
    await _first();
    return _file.readAsBytes();
  }
}

class _Unreadable extends Fake implements File {
  _Unreadable(this._file);

  final File _file;

  @override
  String get path => _file.path;
  @override
  Directory get parent => _file.parent;
  @override
  Future<FileStat> stat() => _file.stat();
  @override
  Future<bool> exists() => _file.exists();
  @override
  Future<Uint8List> readAsBytes() async => throw const FileSystemException('in use');
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async => throw const FileSystemException('in use');
}

void main() {
  final at = DateTime(2026, 10, 2, 9);
  DateTime after(int minutes) => at.add(Duration(minutes: minutes));

  useFakeServerForEachTest();

  Future<(LogDevice, LogDevice)> twoDevices({Future<int?> Function()? keepDays}) async {
    final (a, _) = await registered();
    final b = await secondDevice();
    return (LogDevice(a, keepDays: keepDays), LogDevice(b));
  }

  int tombstones() => server.records.values.where((record) => record['deleted'] == true).length;

  test('the last log of a host is on every device, and the next one takes its place', () async {
    final (a, b) = await twoDevices();
    final connection = ConnectionLogEntry(
      id: a.vault.newId(),
      label: 'ops@db.example.com',
      startedAt: at,
      hostId: a.host,
      device: 'Office PC',
    );
    await a.vault.logConnection(connection);
    await a.record('first\n', after(1), connection: connection.id);
    await a.sync();
    await b.sync();

    final there = (await b.logs.saved()).single;
    expect(await b.texts(), ['first\n']);
    expect(
      (there.isHere, there.otherDevice, there.address, there.startedAt, there.writtenAt, there.isOnlyTheEnd),
      (false, 'Office PC', 'ops@db.example.com', after(-4), after(1), false),
    );
    expect(LogOwners(b.vault).logOf(b.vault.history.single, [there]), there, reason: 'its line in the history');
    expect(LogOwners(b.vault).hostOf(there)?.host.name, 'Database');
    expect(await b.logs.containing('FIRST', [there]).map((found) => found.$2).toList(), ['first']);
    expect(utf8.decode(await b.logs.copyOf(there).expand((piece) => piece).toList()), 'first\n');

    await b.record('second\n', after(20));
    await b.sync();
    await a.sync();
    expect(await a.texts(), ['second\n', 'first\n'], reason: 'the device keeps its own logs');
    expect(await b.texts(), ['second\n']);
    expect(a.vault.sessionLogs, hasLength(1));
    expect(tombstones(), 0);
  });

  group('a newer log of another device is never replaced by an older one', () {
    test('that ended earlier and was not sent then', () async {
      final (a, b) = await twoDevices();
      server.offline = true;
      final open = await a.logs.start(label: 'ops@db.example.com', hostId: a.host, at: at);
      open.add('older\n');
      a.vault.lock();
      await open.close();
      await a.logs.shared;
      server.offline = false;
      await b.record('newer\n', DateTime.now().add(const Duration(hours: 1)));
      await b.sync();

      server.offline = true;
      expect(await a.vault.unlock(password), isTrue);
      await a.sync();
      final other = HostEntry(id: a.vault.newId(), name: 'Web', host: 'web.example.com', username: 'ops');
      await a.vault.put(other);
      await a.record('another host\n', after(1), hostId: other.id);
      expect(a.vault.sessionLogs.map((log) => log.hostId), [other.id], reason: 'only the log that just ended');

      server.offline = false;
      await a.sync();
      await b.sync();
      expect(await b.texts(), ['newer\n', 'another host\n']);
      expect(await a.texts(), ['newer\n', 'older\n', 'another host\n']);
    });

    test('that is sent at the same moment', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.record('newer\n', after(10));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await a.record('older\n', after(5));
      server.duringPush = () async {
        server.duringPush = null;
        await b.device.engine.sync();
      };
      await a.sync();
      await b.sync();
      expect(a.vault.sessionLogs.single.logId, (await b.named('newer\n')).id);
      expect(await b.texts(), ['newer\n']);
      expect(a.allSent && b.allSent, isTrue);
    });

    test('that arrives while the older one is read', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.record('newer\n', after(10));
      await b.sync();
      var arrived = false;
      await IOOverrides.runZoned(
        () => a.record('older\n', after(5)),
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          return path.endsWith('.log')
              ? _ReadLater(file, () async {
                  if (arrived) return;
                  arrived = true;
                  await Zone.root.run(a.device.engine.sync);
                })
              : file;
        },
      );
      expect(arrived, isTrue);
      await a.sync();
      await b.sync();
      expect(await b.texts(), ['newer\n']);
      expect(a.vault.sessionLogs.single.logId, (await b.named('newer\n')).id);
    });

    test('that was commented on at the same moment', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await a.record('newer\n', after(10));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await b.logs.changeNote(await b.named('first\n'), comment: 'Look here');
      await a.sync();
      await b.sync();
      await a.sync();
      expect(await b.texts(), ['newer\n']);
      expect((await b.named('newer\n')).note, noLogNote);
    });
  });

  test('a log that ended while the vault was locked is shared after the next unlock', () async {
    final (a, b) = await twoDevices();
    final open = await a.logs.start(label: 'ops@db.example.com', hostId: a.host, at: at);
    a.vault.lock();
    open.add('while locked\n');
    await open.close();
    expect(await a.vault.unlock(password), isTrue);
    expect(a.vault.sessionLogs, isEmpty);
    await a.sync();
    await b.sync();
    expect(await b.texts(), ['while locked\n']);
  });

  testWidgets('the app shares the last log of a host after its own first sync', (tester) async {
    final a = (await tester.runAsync(() async => (await registered()).$1.handOver()))!;
    final home = Directory('${dir.path}/logs');
    final logs = (await tester.runAsync(() async {
      final account = a.account;
      await a.setAccount(null);
      final logs = logsIn(home, a);
      await saveLog(logs, 'ops@db.example.com', at, 'before\n', hostId: a.hosts.single.id);
      await a.setAccount(account);
      a.lock();
      return logs;
    }))!;
    await tester.pumpWidget(
      TildeckApp(
        vault: a,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(client: server.client),
        syncClient: server.client,
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        showKeyBar: false,
        logs: logs,
      ),
    );
    expect(await tester.resultOf(() => a.unlock(password)), isTrue);
    await tester.until(() => a.sessionLogs.isNotEmpty && a.dirtyRecords.isEmpty, 'the log to be sent');
    await tester.pumpWidget(const SizedBox());
    await tester.untilSaved(a);
  });

  test('a damaged log is synced up to the damage, and says so on the other device too', () async {
    final (a, b) = await twoDevices();
    final open = await a.logs.start(label: 'ops@db.example.com', hostId: a.host, at: at);
    a.vault.lock();
    open.add('whole\n');
    await open.flush();
    open.add('damaged\n');
    await open.close();
    final file = logFilesIn(a.home).single;
    await file.writeAsBytes((await file.readAsBytes())..last ^= 1);
    expect(await a.vault.unlock(password), isTrue);
    await a.sync();
    await b.sync();
    final there = (await b.logs.saved()).single;
    expect(await b.logs.read(there), (text: 'whole\n', cut: false, onlySynced: true, damaged: true));
    var said = false;
    expect(await utf8.decodeStream(b.logs.copyOf(there, onDamaged: () => said = true)), 'whole\n');
    expect(said, isTrue);
  });

  test('without an account nothing is copied into the vault, and with one only the last log of a host is', () async {
    final a = LogDevice(await Device('a').load());
    await a.vault.create(password);
    await a.vault.put(HostEntry(id: a.vault.newId(), name: 'Database', host: 'db.example.com', username: 'ops'));
    await a.record('first\n', after(1));
    await a.record('second\n', after(10));
    expect(a.vault.sessionLogs, isEmpty);
    await a.device.accounts.register(
      address: address,
      email: email,
      password: password,
      recoveryKey: await a.device.accounts.newRecoveryKey(password),
      locale: 'en',
      deviceName: 'Office PC',
    );
    await a.sync();
    final b = LogDevice(await secondDevice());
    expect(await b.texts(), ['second\n']);
  });

  test('logs of servers that are not saved, and logs from before the update, stay on the device', () async {
    final (a, _) = await twoDevices();
    final unsaved = await a.logs.start(label: 'root@10.0.0.7', at: at);
    unsaved.add('not saved\n');
    await unsaved.close();
    final plain = await savePlainLog(a.home, '2026-10-02 08-00-00 ops@db.example.com.log', 'from before\n');
    await a.unlockAgain();
    await untilTrue(() => !plain.existsSync());
    await a.unlockAgain();
    expect((await a.texts()).toSet(), {'not saved\n', 'from before\n'});
    expect(a.vault.sessionLogs, isEmpty);
  });

  group('a bookmark', () {
    test('keeps a synced log beside the next one, until it is removed', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('first\n'), bookmarked: true);
      await b.logs.changeNote(await b.named('first\n'), comment: 'Before the upgrade');
      await b.sync();
      await a.record('second\n', after(10));
      await a.sync();
      await b.sync();
      expect(await b.texts(), ['second\n', 'first\n']);
      const kept = (bookmarked: true, comment: 'Before the upgrade');
      expect((await b.named('first\n')).note, kept);
      expect((await a.named('first\n')).note, kept, reason: 'the device that recorded it shows it too');

      await a.logs.changeNote(await a.named('first\n'), bookmarked: false);
      await a.sync();
      await b.sync();
      expect(await b.texts(), ['second\n']);
      expect((await a.named('first\n')).note, (bookmarked: false, comment: 'Before the upgrade'));
    });

    test('made while another device sends a newer log is not lost, and neither is that log', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('first\n'), bookmarked: true);
      await a.record('second\n', after(10));
      await a.sync();
      await b.sync();
      await a.sync();
      for (final device in [a, b]) {
        expect(device.vault.sessionLogs.map((log) => log.note.bookmarked), [false, true]);
      }
      expect(await b.texts(), ['second\n', 'first\n']);
    });

    test('or a comment made on another device stays with the log when the next one takes its place', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('first\n'), comment: 'Look here');
      await b.sync();
      await a.sync();
      await a.record('second\n', after(10));
      await a.sync();
      expect((await a.named('first\n')).note.comment, 'Look here');
    });

    test('on a log that is just being shared is kept', () async {
      final (a, _) = await twoDevices();
      final hosts = [for (var i = 0; i < 3; i++) a.vault.newId()];
      for (final id in hosts) {
        await a.vault.put(HostEntry(id: id, name: id, host: '$id.example.com', username: 'ops'));
      }
      await a.record('one\n', after(1), hostId: hosts[0]);
      await a.record('two\n', after(2), hostId: hosts[1]);
      final open = await a.logs.start(label: 'ops@db.example.com', hostId: hosts[2], at: after(3));
      open.add('three\n');
      final log = (await a.logs.saved()).singleWhere((log) => log.recording);
      Future<LogNote>? bookmark;
      await IOOverrides.runZoned(
        () async {
          await open.close();
          await a.logs.shared;
        },
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          return path.endsWith('.json') && path.startsWith(encryptedIn(a.home).path) && !path.contains(log.id)
              ? _ReadLater(file, () async {
                  bookmark ??= a.logs.changeNote(log, bookmarked: true);
                })
              : file;
        },
      );
      expect((await bookmark!).bookmarked, isTrue);
      await a.sync();
      expect((await a.named('three\n')).note.bookmarked, isTrue);
      expect(a.vault.sessionLogs.singleWhere((shared) => shared.logId == log.id).note.bookmarked, isTrue);
    });

    for (final syncsFirst in [true, false]) {
      test(
        'or a comment that could not be saved here is saved ${syncsFirst ? 'at the next sync' : 'before the next log'}',
        () async {
          final (a, b) = await twoDevices();
          final first = await a.record('first\n', after(1));
          await a.sync();
          await b.sync();
          await b.logs.changeNote(await b.named('first\n'), comment: 'Look here');
          await b.sync();
          final inTheWay = await Directory('${encryptedIn(a.home).path}/${first.id}.json.tmp').create();
          await a.sync();
          await inTheWay.delete();
          if (syncsFirst) await a.sync();
          await a.record('second\n', after(10));
          await a.sync();
          expect((await a.named('first\n')).note.comment, 'Look here');
        },
      );
    }

    test('or a comment that still cannot be saved here keeps the next log from taking the place', () async {
      final (a, b) = await twoDevices();
      final first = await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('first\n'), comment: 'Look here');
      await b.sync();
      final inTheWay = await Directory('${encryptedIn(a.home).path}/${first.id}.json.tmp').create();
      await a.sync();
      await a.record('second\n', after(10));
      await a.sync();
      await a.unlockAgain();
      expect(a.vault.sessionLogs.single.note.comment, 'Look here');
      await inTheWay.delete();
      await a.sync();
      expect((await a.named('first\n')).note.comment, 'Look here');
      await b.sync();
      expect(await b.texts(), ['second\n']);
    });

    test('or a comment that cannot be saved here does not hold up the logs of other hosts', () async {
      final (a, b) = await twoDevices();
      final other = a.vault.newId();
      await a.vault.put(HostEntry(id: other, name: 'Web', host: 'web.example.com', username: 'ops'));
      final first = await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('first\n'), comment: 'Look here');
      await b.sync();
      await Directory('${encryptedIn(a.home).path}/${first.id}.json.tmp').create();
      await a.sync();
      await a.record('web\n', after(10), hostId: other, label: 'ops@web.example.com');
      await a.sync();
      await b.sync();
      expect(await b.texts(), unorderedEquals(['first\n', 'web\n']));
    });

    test('or a comment is kept when the vault is locked while it is being saved', () async {
      final (a, b) = await twoDevices();
      final first = await a.record('first\n', after(1));
      await a.sync();
      final log = await a.named('first\n');
      var locked = false;
      await IOOverrides.runZoned(
        () => a.logs.changeNote(log, comment: 'Look here'),
        createFile: (path) {
          if (path.endsWith('${first.id}.json.tmp') && !locked) {
            locked = true;
            a.vault.lock();
          }
          return Zone.root.run(() => File(path));
        },
      );
      expect(locked, isTrue);
      await a.unlockAgain();
      await b.sync();
      expect((await a.named('first\n')).note.comment, 'Look here');
      expect((await b.named('first\n')).note.comment, 'Look here');
    });

    test('or a comment that arrives while the next log is just taking the place is kept', () async {
      final (a, b) = await twoDevices();
      await a.record('first\n', after(1));
      await a.sync();
      await b.sync();
      final open = await a.logs.start(label: 'ops@db.example.com', hostId: a.host, at: after(5));
      open.add('second\n');
      final second = (await a.logs.saved()).singleWhere((log) => log.recording);
      var comments = 0;
      await IOOverrides.runZoned(
        () async {
          await open.close();
          await a.logs.shared;
        },
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          return path.endsWith('${second.id}.json')
              ? _ReadLater(file, () async {
                  if (comments == 8 || a.vault.sessionLogs.single.logId == second.id) return;
                  await b.logs.changeNote(await b.named('first\n'), comment: '${++comments}');
                  await b.device.engine.sync();
                  await a.device.engine.sync();
                })
              : file;
        },
      );
      expect(comments, greaterThan(1));
      await a.sync();
      expect((await a.named('first\n')).note.comment, '$comments');
      await b.sync();
      expect(await b.texts(), ['second\n']);
    });

    test('made on another device is waited for also when a deletion was stuck since the last sync', () async {
      Completer<int?>? stuck;
      final (a, b) = await twoDevices(keepDays: () => stuck?.future ?? Future.value(30));
      await a.record('old\n', DateTime.now().subtract(const Duration(days: 29)));
      await a.sync();
      await b.sync();
      await withClock(Clock.fixed(DateTime.now().add(const Duration(days: 9))), () async {
        await a.logs.deleteOld();
        final held = stuck = Completer();
        await a.sync();
        await b.logs.changeNote(await b.named('old\n'), bookmarked: true);
        await b.sync();
        server.offline = true;
        await a.sync();
        stuck = null;
        held.complete(30);
        await a.logs.deleteOld();
        expect((await a.named('old\n')).isHere, isTrue);
        server.offline = false;
        await a.sync();
        await a.logs.deleteOld();
      });
      final old = await a.named('old\n');
      expect((old.isHere, old.note.bookmarked), (true, true));
    });

    test('removed on another device lets the old log be deleted at the first sync', () async {
      final (a, b) = await twoDevices(keepDays: () async => 30);
      await a.record('old\n', DateTime.now().subtract(const Duration(days: 29)));
      await a.logs.changeNote(await a.named('old\n'), bookmarked: true);
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('old\n'), bookmarked: false);
      await b.sync();
      await withClock(Clock.fixed(DateTime.now().add(const Duration(days: 9))), () async {
        a.vault.lock();
        server.offline = true;
        expect(await a.vault.unlock(password), isTrue);
        await a.logs.deleteOld();
        server.offline = false;
        await a.sync();
        await a.logs.deleteOld();
      });
      expect((await a.named('old\n')).isHere, isFalse, reason: 'only the synced copy is left');
    });

    test('made on another device while this one lost its connection is waited for', () async {
      final (a, b) = await twoDevices(keepDays: () async => 30);
      await a.record('old\n', DateTime.now().subtract(const Duration(days: 29)));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('old\n'), bookmarked: true);
      await b.sync();
      server.offline = true;
      final later = DateTime.now().add(const Duration(days: 9));
      await withClock(Clock.fixed(later), () async {
        await a.record('new\n', later);
        await a.logs.deleteOld();
        expect((await a.named('old\n')).isHere, isTrue);
        server.offline = false;
        await a.sync();
        await a.logs.deleteOld();
      });
      final old = await a.named('old\n');
      expect((old.isHere, old.note.bookmarked), (true, true));
    });

    test('that has not arrived yet is waited for also when a newer log took the place of the synced copy', () async {
      final (a, b) = await twoDevices(keepDays: () async => 30);
      await a.record('old\n', DateTime.now().subtract(const Duration(days: 29)));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('old\n'), bookmarked: true);
      await b.sync();
      a.vault.lock();
      server.offline = true;
      final later = DateTime.now().add(const Duration(days: 9));
      await withClock(Clock.fixed(later), () async {
        expect(await a.vault.unlock(password), isTrue);
        await a.record('new\n', later);
        await a.logs.deleteOld();
        expect((await a.named('old\n')).isHere, isTrue);
        server.offline = false;
        await a.sync();
        await a.logs.deleteOld();
      });
      final old = await a.named('old\n');
      expect((old.isHere, old.note.bookmarked), (true, true));
    });

    test('that has not arrived yet is waited for before old logs are deleted', () async {
      final (a, b) = await twoDevices(keepDays: () async => 30);
      await a.record('old\n', DateTime.now().subtract(const Duration(days: 29)));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('old\n'), bookmarked: true);
      await b.sync();
      a.vault.lock();
      server.offline = true;
      await withClock(Clock.fixed(DateTime.now().add(const Duration(days: 9))), () async {
        expect(await a.vault.unlock(password), isTrue);
        await a.logs.deleteOld();
        expect((await a.named('old\n')).isHere, isTrue);
        server.offline = false;
        await a.sync();
        await a.logs.deleteOld();
      });
      expect((await a.named('old\n')).isHere, isTrue);
    });

    test('made on another device keeps the log from being deleted with the old ones', () async {
      final (a, b) = await twoDevices(keepDays: () async => 30);
      await a.record('old\n', after(1));
      await a.sync();
      await b.sync();
      await b.logs.changeNote(await b.named('old\n'), bookmarked: true);
      await b.sync();
      await a.sync();
      await a.logs.deleteOld();
      expect((await a.named('old\n')).isHere, isTrue);
      await a.logs.changeNote(await a.named('old\n'), bookmarked: false);
      await a.logs.deleteOld();
      expect((await a.named('old\n')).isHere, isFalse, reason: 'only the synced copy is left');
    });
  });

  test('two devices that each made the first log of a host end with the newer one', () async {
    final (a, b) = await twoDevices();
    await a.record('older\n', after(1));
    await b.record('newer\n', after(10));
    await a.sync();
    await b.sync();
    await a.sync();
    await b.sync();
    expect(await b.texts(), ['newer\n']);
    expect(a.vault.sessionLogs, hasLength(1));
    expect(a.allSent && b.allSent, isTrue);
  });

  test('a synced log deleted on one device does not come back from the one that recorded it', () async {
    final (a, b) = await twoDevices();
    await a.record('first\n', after(1));
    await a.sync();
    await b.sync();
    expect(await b.logs.delete(await b.logs.saved()), 0);
    await b.sync();
    await a.sync();
    await a.unlockAgain();
    await b.sync();
    expect(await b.texts(), isEmpty);
    expect(await a.texts(), ['first\n']);

    await a.record('second\n', after(10));
    await a.sync();
    expect(await a.logs.delete([await a.named('second\n')]), 0);
    await a.sync();
    await b.sync();
    expect(await b.texts(), isEmpty);
    expect(await a.texts(), ['first\n']);
  });

  group('deleting a host', () {
    test('deletes its synced log but not a bookmarked one, and undo brings both back', () async {
      final (a, b) = await twoDevices();
      await a.record('bookmarked\n', after(1));
      await a.logs.changeNote(await a.named('bookmarked\n'), bookmarked: true);
      await a.record('last\n', after(10));
      await a.sync();
      await b.sync();
      final undo = await changeForNow(b.vault, deleting: b.vault.hosts);
      expect(await b.texts(), ['bookmarked\n']);
      await undo();
      expect(await b.texts(), ['last\n', 'bookmarked\n']);
      await changeForNow(b.vault, deleting: b.vault.hosts);
      await b.sync();
      await a.sync();
      expect(a.vault.sessionLogs.map((log) => log.note.bookmarked), [true]);
    });

    test('on one device also deletes the log that another one sent meanwhile', () async {
      final (a, b) = await twoDevices();
      await b.vault.delete(b.host);
      await a.record('last\n', after(1));
      await b.sync();
      await a.sync();
      await b.sync();
      expect(a.vault.hosts, isEmpty);
      expect(a.vault.sessionLogs, isEmpty);
      expect(b.vault.sessionLogs, isEmpty);
    });
  });

  test('a deletion of a host that no device made leaves its log on every device', () async {
    final (a, _) = await registered();
    final first = LogDevice(a);
    await first.record('kept\n', after(1));
    await first.sync();
    final host = server.records[first.host]!, asSent = Map.of(host);
    host.addAll({'deleted': true, 'ct': null, 'nonce': null});
    final second = LogDevice(await secondDevice());
    await second.sync();
    expect(second.vault.isDeleted(asSent['id'] as String), isTrue);
    await first.sync();
    expect(second.vault.sessionLogs, hasLength(1));
    expect(first.vault.sessionLogs, hasLength(1));
  });

  test('a log whose local copy cannot be opened is read from its synced copy', () async {
    final (a, _) = await twoDevices();
    await a.record('text\n', after(1));
    await a.sync();
    final key = encryptedIn(a.home).listSync().whereType<File>().singleWhere((file) => file.path.contains('key-'));
    await key.writeAsString('damaged');
    await a.unlockAgain();
    final log = (await a.logs.saved()).single;
    expect((log.readable, log.isHere), (true, false));
    expect(await a.texts(), ['text\n']);
  });

  for (final (what, isIt) in [
    ('text', (String path) => path.endsWith('.log')),
    ('key', (String path) => path.contains('key-')),
  ]) {
    test('a log whose $what file cannot be read now is read from its synced copy', () async {
      final (a, _) = await twoDevices();
      await a.record('text\n', after(1));
      await a.sync();
      a.vault.lock();
      server.offline = true;
      await IOOverrides.runZoned(
        () async {
          expect(await a.vault.unlock(password), isTrue);
          expect((await a.logs.saved()).single.isHere, isFalse);
          expect(await a.texts(), ['text\n']);
        },
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          return path.startsWith(a.home.path) && isIt(path) ? _Unreadable(file) : file;
        },
      );
    });
  }

  test('a log takes the place of one whose local copy was damaged', () async {
    final (a, b) = await twoDevices();
    final first = await a.record('first\n', after(1));
    await a.sync();
    File('${encryptedIn(a.home).path}/${first.id}.json').writeAsBytesSync([0xFF, 0xFE, 0xFF]);
    await a.unlockAgain();
    await a.record('second\n', after(10));
    await a.sync();
    await b.sync();
    expect(await b.texts(), ['second\n']);
  });

  for (final part in ['log', 'json']) {
    test('a log whose .$part file could not be read when its session ended is synced later', () async {
      final (a, b) = await twoDevices();
      await a.sync();
      final open = await a.logs.start(label: 'ops@db.example.com', hostId: a.host, at: at);
      open.add('text\n');
      final log = (await a.logs.saved()).single;
      await IOOverrides.runZoned(
        () async {
          await open.close();
          await a.logs.shared;
          await a.sync();
        },
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          return path.endsWith('${log.id}.$part') ? _Unreadable(file) : file;
        },
      );
      expect(a.vault.sessionLogs, isEmpty);
      await a.sync();
      await b.sync();
      expect(await b.texts(), ['text\n']);
    });
  }

  test('logs go on syncing while the deletion of old ones is stuck', () async {
    final (a, b) = await twoDevices(keepDays: () => Completer<int?>().future);
    await a.sync();
    await a.record('text\n', after(1));
    await a.sync();
    await b.sync();
    expect(await b.texts(), ['text\n']);
  });

  group('the size of a synced log', () {
    String noise(int length) {
      final random = Random(7);
      return String.fromCharCodes([for (var i = 0; i < length; i++) 0x80 + random.nextInt(0x700)]);
    }

    test('stays under the limit of the server also for text that cannot be compressed', () async {
      final (a, b) = await twoDevices();
      final connections = [
        for (var i = 0; i < PersonalVault.historyLimit; i++)
          ConnectionLogEntry(id: a.vault.newId(), label: 'ops@db.example.com', startedAt: after(i), hostId: a.host),
      ];
      await a.vault.putAll(connections);
      final open = await a.logs.start(label: 'ops@db.example.com', hostId: a.host, at: at);
      connections.map((connection) => connection.id).forEach(open.addConnection);
      open.add(noise(SyncedLogs.longestText));
      await open.close();
      await a.logs.shared;
      await a.logs.changeNote((await a.logs.saved()).single, bookmarked: true, comment: '\u05D0' * longestLogComment);
      await a.sync();
      await b.sync();
      final synced = b.vault.sessionLogs.single;
      expect(synced.connections, hasLength(PersonalVault.historyLimit));
      expect(synced.cut, isTrue);
      expect(synced.textBytes, closeTo(SyncedLogs.longestText, 4096));
      final longest = server.records.values.map((record) => (record['ct'] as String).length).reduce(max);
      expect(longest, inInclusiveRange(_limit ~/ 4, _limit * 3 ~/ 4));
    });

    test('that is too large after all leaves it out, and everything else goes on syncing', () async {
      final (a, b) = await twoDevices();
      final web = HostEntry(id: a.vault.newId(), name: 'Web', host: 'web.example.com', username: 'ops');
      await a.vault.put(web);
      await a.record('too large\n', after(1), label: noise(_limit));
      await a.record('fits\n', after(1), hostId: web.id);
      await a.sync();
      await b.sync();
      expect(a.allSent, isTrue);
      expect(b.vault.hosts, hasLength(2));
      expect(await b.texts(), ['fits\n']);
      expect((await a.texts()).toSet(), {'fits\n', 'too large\n'});
    });
  });

  group('of a long log', () {
    Future<({String text, bool cut, bool onlySynced, bool damaged})> syncedOf(String text) async {
      final (a, b) = await twoDevices();
      await a.record(text, after(1));
      await a.sync();
      await b.sync();
      return b.logs.read((await b.logs.saved()).single);
    }

    test('the end is synced, from the start of a line', () async {
      final (:text, :cut, :onlySynced, damaged: _) = await syncedOf(
        [for (var i = 0; i < 50000; i++) 'line $i\n'].join(),
      );
      expect((cut, onlySynced), (true, true));
      expect(text, endsWith('line 49998\nline 49999\n'));
      expect(text, startsWith('line '));
      expect(text.length, closeTo(SyncedLogs.longestText, 20));
    });

    test('that is one line, as of a progress bar, whole characters are synced and not only the last prompt', () async {
      final (:text, :cut, onlySynced: _, damaged: _) = await syncedOf('${'a${'€' * 200000}'}\nops@db:~\$ ');
      expect(cut, isTrue);
      expect(text, endsWith('€\nops@db:~\$ '));
      expect(text.runes.where((rune) => rune == 0x20AC).length, greaterThan(80000));
      expect(text.contains('\uFFFD'), isFalse);
    });
  });

  test('an app version that does not know synced logs keeps them as they are', () async {
    final (a, b) = await twoDevices();
    await a.record('${[for (var i = 0; i < 50000; i++) 'line $i\n'].join()}end\n', after(1));
    final log = a.vault.sessionLogs.single;
    await a.vault.delete(log.id);
    final id = a.vault.newId();
    const unknownHere = 'session_log_of_a_later_version';
    await a.vault.put(UnknownEntry(id: id, type: unknownHere, data: log.dataJson()));
    await a.sync();
    await b.sync();
    final sent = Map.of(server.records[id]!);

    await b.vault.put(HostEntry(id: b.host, name: 'Renamed', host: 'db.example.com', username: 'ops'));
    await b.unlockAgain();
    await b.sync();
    expect(b.vault.damaged, isEmpty);
    expect(b.allSent, isTrue);
    expect(server.records[id], sent);
    final file = jsonDecode(File('${dir.path}/b.json').readAsStringSync()) as Map<String, dynamic>;
    final kept = (file['records'] as List).cast<Map<String, dynamic>>().singleWhere((record) => record['id'] == id);
    expect((kept['version'], kept['ct']), (sent['version'], sent['ct']));
    final again = SessionLogEntry.fromJson(id, b.vault.entry<UnknownEntry>(id)!.data);
    expect(again.dataJson(), log.dataJson());
    expect(utf8.decode(SyncedLogs.textOf(again)), endsWith('line 49999\nend\n'));
  });
}
