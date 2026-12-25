import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/terminal/session_log.dart';
import 'package:tildeck/terminal/log_note.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';
import 'log_support.dart';

class _HugeFile extends Fake implements File {
  static const pieces = 5000;
  var read = 0;

  @override
  String get path => '/logs/huge.log';

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    while (read < pieces) {
      read++;
      yield List.filled(1024, 120);
      await Future<void>.delayed(Duration.zero);
    }
  }
}

void main() {
  final at = DateTime(2026, 10, 2, 9);

  test('two sessions that open in the same second keep their own logs', () async {
    final (logs, dir) = await newLogs();
    await saveLog(dir, 'ops@web', at, 'first');
    await saveLog(dir, 'ops@web', at, 'second');
    final saved = await logs.saved();
    expect({for (final log in saved) (await logs.read(log)).text}, {'first', 'second'});
    expect(saved.map((log) => log.address), ['ops@web', 'ops@web']);
  });

  test('a session that showed nothing leaves no log, and a log that was removed closes quietly', () async {
    final (logs, dir) = await newLogs();
    final silent = await logs.start('ops@down', at);
    expect(await logs.saved(), hasLength(1), reason: 'it may still show something');
    await silent.close();
    expect(_files(dir), isEmpty);
    final removed = await logs.start('ops@gone', at);
    await removed.file.delete();
    await removed.close();
  });

  test('the list has the newest first, and only what Tildeck saved', () async {
    final (logs, dir) = await newLogs();
    await saveLog(dir, 'ops@web:2222', at, 'text');
    await saveLog(dir, 'COM3', at.add(const Duration(days: 1)), 'text');
    await File('${dir.path}/notes.txt').writeAsString('mine');
    await File('${dir.path}/2026-10-02 notes.log').writeAsString('mine');
    expect(
      [for (final log in await logs.saved()) (log.address, log.startedAt)],
      [('COM3', at.add(const Duration(days: 1))), ('ops@web_2222', at)],
    );
    expect(await const SessionLogs(folder: _missing).saved(), isEmpty);
  });

  test('old logs are deleted by their last output, but nothing else and not one that is being written', () async {
    final (logs, dir) = await newLogs();
    final now = at.add(const Duration(days: 40));
    await saveLog(dir, 'old', at, 'text', connection: 'old');
    await saveLog(dir, 'long', at, 'text', until: now.subtract(const Duration(days: 2)));
    final open = await logs.start('open', at);
    await open.file.setLastModified(at);
    final notes = await File('${dir.path}/notes.txt').writeAsString('mine');
    await notes.setLastModified(at);

    await logs.deleteOlderThan(null, now);
    expect(await logs.saved(), hasLength(3));
    await logs.deleteOlderThan(30, now);
    expect({for (final log in await logs.saved()) log.address}, {'long', 'open'});
    expect(Directory('${dir.path}/connections').listSync(), hasLength(1), reason: 'only the one of the open log');
    expect(notes.existsSync(), isTrue);
    expect(await logs.delete(await logs.saved()), 1, reason: 'the open one stays');
    await open.close();
  });

  test('a bookmarked log outlives the time limit, and its note goes with it when it is deleted', () async {
    final (logs, dir) = await newLogs();
    final kept = await saveLog(dir, 'kept', at, 'text');
    final commented = await saveLog(dir, 'commented', at, 'text');
    await writeLogNote(kept, (bookmarked: true, comment: 'the outage'));
    await writeLogNote(commented, (bookmarked: false, comment: 'nothing'));
    await logs.deleteOlderThan(30, at.add(const Duration(days: 40)));
    final left = await logs.saved();
    expect([for (final log in left) (log.address, log.note)], [('kept', (bookmarked: true, comment: 'the outage'))]);
    expect(Directory('${dir.path}/notes').listSync(), hasLength(1));

    await writeLogNote(kept, noLogNote);
    expect(Directory('${dir.path}/notes').listSync(), isEmpty);
    await writeLogNote(kept, (bookmarked: true, comment: ''));
    expect(await logs.delete(left), 0);
    expect(Directory('${dir.path}/notes').listSync(), isEmpty);
    await expectLater(writeLogNote(kept, (bookmarked: true, comment: '')), throwsA(isA<FileSystemException>()));
  });

  test('a log whose note cannot be read or is damaged is kept until its bookmark is removed', () async {
    final (logs, dir) = await newLogs();
    final late = at.add(const Duration(days: 40));
    final damaged = [
      for (final (name, note) in [
        ('cut', '{"bookm'),
        ('list', '[1]'),
        ('empty', ''),
        ('bare', '{}'),
        ('odd', '{"bookmarked": "no", "comment": "mine"}'),
      ])
        (await saveLog(dir, name, at, 'text'), note),
    ];
    final locked = await saveLog(dir, 'locked', at, 'text');
    await saveLog(dir, 'plain', at, 'text');
    await Directory(logNoteFile(locked).path).create(recursive: true);
    for (final (log, note) in damaged) {
      await logNoteFile(log).writeAsString(note);
    }
    await logs.deleteOlderThan(30, late);
    expect({for (final log in await logs.saved()) log.address}, {'cut', 'list', 'empty', 'bare', 'odd', 'locked'});
    expect((await logs.saved()).every((log) => log.note.bookmarked), isTrue);

    for (final (log, _) in damaged) {
      await changeLogNote(log, bookmarked: false);
    }
    await logs.deleteOlderThan(30, late);
    expect({for (final log in await logs.saved()) log.address}, {'locked'});
  });

  test('the text search finds a word across the pieces a file is read in, in any case', () async {
    final (logs, dir) = await newLogs();
    const piece = 64 * 1024;
    await saveLog(dir, 'far', at, '${'x' * (piece - 20)}\nkernel: Out Of Memory: killed\n${'y' * piece}');
    await saveLog(dir, 'other', at, 'all is well');
    await saveLog(dir, 'emoji', at, '${'\u{1F600}' * 200}out of memory${'\u{1F600}' * 200}');
    final found = await logs.containing('out of memory', await logs.saved()).toList();
    final lines = {for (final (log, line) in found) log.address: line};
    expect(lines.keys, {'far', 'emoji'});
    expect(lines['far'], 'kernel: Out Of Memory: killed');
    expect(lines['emoji'], contains('out of memory'));
    expect(await logs.containing('  ', await logs.saved()).toList(), isEmpty);
  });

  test('a search that is no longer wanted stops reading a huge log', () async {
    final file = _HugeFile();
    final huge = SavedLog(file: file, address: 'ops@web', startedAt: at, writtenAt: at, size: 1);
    final search = const SessionLogs().containing('nowhere', [huge, huge]).listen((_) {});
    while (file.read < 5) {
      await Future<void>.delayed(Duration.zero);
    }
    await search.cancel();
    expect(file.read, lessThan(20));
  });

  test('a very long log is shown from its end, in lines a screen can draw', () async {
    final (logs, dir) = await newLogs();
    await saveLog(dir, 'short', at, 'one\ntwo\n');
    await saveLog(dir, 'wide', at, 'z' * 5000);
    await saveLog(dir, 'long', at, '${'line of text\n' * (SessionLogs.shownAtMost ~/ 12)}the end');
    final saved = {for (final log in await logs.saved()) log.address: await logs.read(log)};
    expect(saved['short'], (text: 'one\ntwo\n', cut: false));
    expect(saved['wide']!.text.split('\n').map((line) => line.length), [2000, 2000, 1000]);
    expect(saved['long']!.cut, isTrue);
    expect(saved['long']!.text, startsWith('line of text\n'));
    expect(saved['long']!.text, endsWith('the end'));
  });

  test('a connection leads to its log from before logs knew their connections, and a log to its host', () async {
    final (logs, dir) = await newLogs();
    ConnectionLogEntry connection(
      String id,
      DateTime started, {
      String? hostId,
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
    final first = connection('1', at.add(const Duration(seconds: 2)), hostId: 'web');
    final again = connection('2', at.add(const Duration(minutes: 3)), hostId: 'web');
    final second = connection('3', at.add(const Duration(hours: 1, seconds: 1)), hostId: 'web');
    final refused = connection('4', at.add(const Duration(minutes: 4)), ended: Duration.zero, failed: true);
    final before = connection('5', at.subtract(const Duration(hours: 1)));
    final vault = await newVault([sampleHost('web'), first, again, second, refused, before]);
    await saveLog(dir, first.label, at, 'one');
    await saveLog(dir, first.label, at.add(const Duration(hours: 1)), 'two');
    await saveLog(dir, 'root@10.0.0.9', at, 'three');
    final saved = await logs.saved();
    final owners = LogOwners(vault);

    Future<String?> textOf(ConnectionLogEntry entry) async => switch (owners.logOf(entry, saved)) {
      final log? => (await logs.read(log)).text,
      null => null,
    };
    expect(await textOf(first), 'one');
    expect(await textOf(again), 'one', reason: 'a reconnection goes on in the same log');
    expect(await textOf(second), 'two');
    expect(await textOf(refused), isNull, reason: 'it never opened');
    expect(await textOf(before), isNull);

    final unknown = saved.firstWhere((log) => log.address == 'root@10.0.0.9');
    final known = saved.firstWhere((log) => log != unknown);
    expect((owners.hostOf(known)?.id, owners.addressOf(known)), ('web', 'ops@web.example.com:2222'));
    expect((owners.hostOf(unknown), owners.addressOf(unknown)), (null, 'root@10.0.0.9'));
  });

  test('a host without history is known by its address now', () async {
    final (logs, dir) = await newLogs();
    final vault = await newVault([sampleHost('web')]);
    await saveLog(dir, 'ops@web.example.com', at, 'one');
    expect(LogOwners(vault).hostOf((await logs.saved()).single)?.id, 'web');
  });

  test('the age limit is kept in the settings, and only known limits are read', () {
    expect(const DeviceSettings().sessionLogDays, isNull);
    final month = const DeviceSettings().copyWith(sessionLogDays: () => 30);
    expect(DeviceSettings.fromJson(month.toJson()), month);
    expect(month.copyWith(sessionLogDays: () => null), const DeviceSettings());
    expect(DeviceSettings.fromJson({'session_log_days': 0}).sessionLogDays, isNull);
  });

  test('a log being written says so until it is closed', () async {
    final (logs, _) = await newLogs();
    final log = await logs.start('ops@web', at);
    log.add('hello');
    expect(SessionLog.isRecording(log.file), isTrue);
    await log.close();
    expect(SessionLog.isRecording(log.file), isFalse);
  });
}

Iterable<File> _files(Directory dir) => dir.listSync(recursive: true).whereType<File>();

Future<Directory> _missing() async => Directory('${Directory.systemTemp.path}/tildeck-no-such-folder');
