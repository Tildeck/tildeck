import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/log_note.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/terminal/synced_logs.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';

Future<(SessionLogs, Directory)> newLogs({PersonalVault? vault, Future<int?> Function()? keepDays}) async {
  final dir = await Directory.systemTemp.createTemp('tildeck-logs');
  addTearDown(() => dir.delete(recursive: true));
  return (logsIn(dir, vault ?? await newVault([]), keepDays: keepDays), dir);
}

SessionLogs logsIn(Directory dir, PersonalVault vault, {Future<int?> Function()? keepDays}) => SessionLogs(
  vault,
  folder: () async => encryptedIn(dir),
  plainFolder: () async => plainIn(dir),
  keepDays: keepDays ?? () async => null,
);

Directory encryptedIn(Directory dir) => Directory('${dir.path}/session_logs');
Directory plainIn(Directory dir) => Directory('${dir.path}/plain');

List<File> logFilesIn(Directory dir) => [
  if (encryptedIn(dir).existsSync())
    for (final file in encryptedIn(dir).listSync())
      if (file is File && file.path.endsWith('.log')) file,
];

Future<SavedLog> saveLog(
  SessionLogs logs,
  String label,
  DateTime at,
  String text, {
  DateTime? until,
  String? connection,
  String? hostId,
}) async {
  final before = {for (final log in await logs.saved()) log.id};
  final log = await logs.start(label: label, hostId: hostId, at: at);
  if (connection != null) log.addConnection(connection);
  withClock(Clock.fixed(until ?? at.add(const Duration(minutes: 5))), () => log.add(text));
  await log.close();
  return (await logs.saved()).firstWhere((log) => !before.contains(log.id));
}

SessionLogEntry logFromAnotherDevice(
  String id,
  String text, {
  required String hostId,
  required String label,
  required DateTime at,
  String device = 'Pixel 9',
  List<String> connections = const [],
  LogNote note = noLogNote,
}) {
  final end = SyncedLogs.endOf(utf8.encode(text));
  return SessionLogEntry(
    id: 'record-of-$id',
    logId: id,
    hostId: hostId,
    label: label,
    startedAt: at,
    endedAt: at.add(const Duration(minutes: 5)),
    device: device,
    connections: connections,
    note: note,
    textBytes: end.bytes,
    cut: end.cut,
    damaged: false,
    gzippedText: end.gzipped,
  );
}

Future<String> onlyTextIn(SessionLogs logs) async => (await logs.read((await logs.saved()).single)).text;

Future<File> savePlainLog(
  Directory dir,
  String name,
  String text, {
  DateTime? until,
  List<String>? connections,
  String? note,
}) async {
  final file = File('${plainIn(dir).path}/$name');
  for (final (path, contents) in [
    (file.path, text),
    if (connections != null) ('${plainIn(dir).path}/connections/$name', connections.map((id) => '$id\n').join()),
    if (note != null) ('${plainIn(dir).path}/notes/$name', note),
  ]) {
    await (await File(path).create(recursive: true)).writeAsString(contents);
  }
  if (until != null) await file.setLastModified(until);
  return file;
}
