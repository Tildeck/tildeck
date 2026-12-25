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

class SessionLog {
  SessionLog._(this.file)
    : _sink = file.openWrite(mode: FileMode.append),
      _connections = connectionsOf(file).openWrite(mode: FileMode.append) {
    _recording.add(file.path);
    _sink.done.ignore();
    _connections.done.ignore();
  }

  final File file;
  final IOSink _sink;
  final IOSink _connections;
  bool _closed = false;
  String _unfinished = '';

  final _passwords = <String>{};
  RegExp? _password;
  String _startOfPassword = '';

  static final _recording = <String>{};
  static bool isRecording(File file) => _recording.contains(file.path);

  static File connectionsOf(File log) => File(
    [log.parent.path, 'connections', log.path.substring(log.parent.path.length + 1)].join(Platform.pathSeparator),
  );

  static final _unfinishedEscape = RegExp(r'\x1b(?:\[[0-?]*[ -/]*|\][^\x07\x1b]*\x1b?|[()*+])?$');
  static const _longestEscape = 4096;
  static const _clipboard = '\x1b]52;';

  static String addressInName(String label) => label.replaceAll(RegExp(r'[^A-Za-z0-9._@-]+'), '_');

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
    final connections = connectionsOf(file);
    await connections.parent.create();
    await connections.writeAsString('');
    return SessionLog._(file);
  }

  static RegExp _anyOf(Iterable<String> passwords) {
    final longestFirst = passwords.toList()..sort((a, b) => b.length.compareTo(a.length));
    return RegExp(longestFirst.map(_asEchoed).join('|'));
  }

  static String _asEchoed(String password) {
    const control = r'[\x00-\x1f\x7f]';
    const outputEndsHere = '( ?$control{0,3}\$)';
    final characters = [for (final rune in password.runes) RegExp.escape(String.fromCharCode(rune))];
    return [
      characters.first,
      for (final next in characters.skip(1)) '(?:$outputEndsHere|(?: ?$control{1,3}|$next\r)?$next)',
      '(?:(\r?\$)|\r${characters.last}|)',
    ].join();
  }

  void hide(String password) {
    if (_closed || password.isEmpty) return;
    _passwords.add(password);
    _password = _anyOf(_passwords);
  }

  void forgetPasswords() {
    _passwords.clear();
    _password = null;
    _startOfPassword = '';
  }

  String _withoutPasswords(String text) {
    final password = _password;
    if (password == null) return text;
    final all = _startOfPassword + text;
    _startOfPassword = '';
    return all.replaceAllMapped(password, (found) {
      final cutShort = [for (var i = 1; i <= found.groupCount; i++) found[i]].nonNulls.isNotEmpty;
      if (!cutShort) return '********';
      _startOfPassword = found[0]!;
      return '';
    });
  }

  void addConnection(String entryId) => _connections.writeln(entryId);

  void add(String output) {
    if (_closed) return;
    final text = _unfinished + output;
    var end = _unfinishedEscape.firstMatch(text)?.start ?? text.length;
    _unfinished = text.substring(end);
    if (_unfinished.length > _longestEscape) {
      if (_unfinished.startsWith(_clipboard)) {
        _unfinished = _unfinished.endsWith('\x1b') ? '$_clipboard\x1b' : _clipboard;
      } else {
        end = text.length;
        _unfinished = '';
      }
    }
    _sink.write(_withoutControls(_withoutPasswords(_withoutEscapes(text.substring(0, end)))));
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    forgetPasswords();
    try {
      await _sink.close();
      await _connections.close();
      if (await file.length() == 0) {
        await file.delete();
        await connectionsOf(file).delete();
      }
    } on FileSystemException {
      return;
    } finally {
      _recording.remove(file.path);
    }
  }

  static String plainText(String output) => _withoutControls(_withoutEscapes(output));

  static String _withoutEscapes(String output) => output.replaceAll(_escapes, '');

  static String _withoutControls(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '').replaceAll(_controls, '');
}
