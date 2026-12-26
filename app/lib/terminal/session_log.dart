import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';

import 'log_file.dart';
import 'log_info.dart';
import 'log_note.dart';

final _escapes = RegExp(
  r'\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()*+][0-9A-Za-z]|\x1b[@-Z\\-_=>78]',
);

final _controls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');

class SessionLog {
  SessionLog(this._writer, this._info, {required this._save, required this._discard, required this._onClosed});

  final LogWriter _writer;
  final Future<void> Function(LogInfo info) _save;
  final Future<void> Function() _discard;
  final void Function() _onClosed;

  LogInfo _info;
  LogInfo get info => _info;

  late DateTime _lastOutput = _info.startedAt;
  DateTime get lastOutput => _lastOutput;

  Future<void>? _closing;
  String _unfinished = '';

  final _waiting = StringBuffer();
  Timer? _due;
  Future<void> _writes = Future.value();

  static const longestWait = Duration(seconds: 1);

  final _passwords = <String>{};
  RegExp? _password;
  String _startOfPassword = '';

  static final _unfinishedEscape = RegExp(r'\x1b(?:\[[0-?]*[ -/]*|\][^\x07\x1b]*\x1b?|[()*+])?$');
  static const _longestEscape = 4096;
  static const _clipboard = '\x1b]52;';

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

  void hide(Iterable<String> passwords) {
    final before = _passwords.length;
    _passwords.addAll(passwords.where((password) => password.isNotEmpty));
    if (_passwords.length > before) _password = _anyOf(_passwords);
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

  void addConnection(String entryId) {
    if (_closing != null) return;
    _info = _info.copyWith(connections: [..._info.connections, entryId]);
    _save(_info).ignore();
  }

  Future<LogNote> changeNote({bool? bookmarked, String? comment}) async {
    final before = _info.note;
    final note = (bookmarked: bookmarked ?? before.bookmarked, comment: comment ?? before.comment);
    _info = _info.copyWith(note: note);
    try {
      await _save(_info);
    } catch (_) {
      _info = _info.copyWith(note: before);
      rethrow;
    }
    return note;
  }

  void add(String output) {
    if (_closing != null) return;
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
    _write(_withoutControls(_withoutPasswords(_withoutEscapes(text.substring(0, end)))));
  }

  void _write(String text) {
    if (text.isEmpty) return;
    _lastOutput = clock.now();
    _waiting.write(text);
    if (_waiting.length >= largestLogChunk) {
      flush();
    } else {
      _due ??= Timer(longestWait, flush);
    }
  }

  Future<void> flush() {
    _due?.cancel();
    _due = null;
    if (_waiting.isEmpty) return _writes;
    final text = utf8.encode('$_waiting');
    _waiting.clear();
    return _writes = _writes.then((_) => _writer.add(text)).then((_) {}, onError: (_) {});
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final heldBack = _withoutControls(_startOfPassword);
    if (heldBack.trim().length == 1) _write(heldBack);
    try {
      await flush();
      await _writer.close();
      if (_writer.isEmpty) {
        await _discard();
      } else {
        _info = _info.copyWith(endedAt: _lastOutput);
        await _save(_info);
      }
    } on FileSystemException {
      return;
    } finally {
      _onClosed();
    }
  }

  static String _withoutEscapes(String output) => output.replaceAll(_escapes, '');

  static String _withoutControls(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '').replaceAll(_controls, '');
}
