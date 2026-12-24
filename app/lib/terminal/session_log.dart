import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Escape sequences: CSI (colors, cursor moves), OSC (titles) ended by BEL
/// or ST, character set choices, and the two-character ones.
final _escapes = RegExp(
  r'\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()*+][0-9A-Za-z]|\x1b[@-Z\\-_=>78]',
);

/// Control characters other than line breaks and tabs.
final _controls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');

Future<Directory> sessionLogsDirectory() async {
  final separator = Platform.pathSeparator;
  if (Platform.isAndroid) {
    final leftOutOfPhoneBackups = '${(await getApplicationSupportDirectory()).parent.path}${separator}no_backup';
    return Directory('$leftOutOfPhoneBackups${separator}logs');
  }
  return Directory('${(await getApplicationDocumentsDirectory()).path}${separator}Tildeck${separator}logs');
}

/// A session's output as plain text in a file: what was on the screen,
/// without colors or cursor movement.
class SessionLog {
  SessionLog._(this.file, this._sink) {
    _recording.add(file.path);
    _sink.done.ignore();
  }

  final File file;
  final IOSink _sink;
  bool _closed = false;
  String _unfinished = '';

  static final _recording = <String>{};
  static bool isRecording(File file) => _recording.contains(file.path);

  static final _unfinishedEscape = RegExp(r'\x1b(?:\[[0-?]*[ -/]*|\][^\x07\x1b]*\x1b?|[()*+])?$');
  static const _longestEscape = 4096;

  static String addressInName(String label) => label.replaceAll(RegExp(r'[^A-Za-z0-9._@-]+'), '_');

  /// A new log in [dir], named by when it started and what it connects to.
  static Future<SessionLog> open(Directory dir, String label, DateTime at) async {
    await dir.create(recursive: true);
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp = '${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}-${two(at.minute)}-${two(at.second)}';
    final name = '${dir.path}${Platform.pathSeparator}$stamp ${addressInName(label)}';
    var file = File('$name.log');
    for (var i = 2; ; i++) {
      try {
        await file.create(exclusive: true);
        break;
      } on PathExistsException {
        file = File('$name ($i).log');
      }
    }
    return SessionLog._(file, file.openWrite(mode: FileMode.append));
  }

  void add(String output) {
    if (_closed) return;
    final text = _unfinished + output;
    final cut = _unfinishedEscape.firstMatch(text)?.start ?? text.length;
    final end = text.length - cut > _longestEscape ? text.length : cut;
    _unfinished = text.substring(end);
    _sink.write(plainText(text.substring(0, end)));
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _sink.close();
      if (await file.length() == 0) await file.delete();
    } on FileSystemException {
      return;
    } finally {
      _recording.remove(file.path);
    }
  }

  /// [output] without escape sequences or control characters; each line
  /// ends with a line feed.
  static String plainText(String output) =>
      output.replaceAll(_escapes, '').replaceAll('\r\n', '\n').replaceAll('\r', '').replaceAll(_controls, '');
}
