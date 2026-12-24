import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/session_log.dart';
import 'package:tildeck/terminal/session_logs.dart';

Future<(SessionLogs, Directory)> newLogs() async {
  final dir = await Directory.systemTemp.createTemp('tildeck-logs');
  addTearDown(() => dir.delete(recursive: true));
  return (SessionLogs(folder: () async => dir), dir);
}

Future<File> saveLog(Directory dir, String label, DateTime at, String text, {DateTime? until}) async {
  final log = await SessionLog.open(dir, label, at);
  log.add(text);
  await log.close();
  await log.file.setLastModified(until ?? at.add(const Duration(minutes: 5)));
  return log.file;
}
