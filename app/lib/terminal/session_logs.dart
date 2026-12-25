import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'log_note.dart';
import 'session_log.dart';

bool logsEndWithVault = Platform.isAndroid;

class SavedLog {
  const SavedLog({
    required this.file,
    required this.address,
    required this.startedAt,
    required this.writtenAt,
    required this.size,
    this.connections,
    this.note = noLogNote,
  });

  static final _name = RegExp(r'^(\d{4})-(\d\d)-(\d\d) (\d\d)-(\d\d)-(\d\d) ([A-Za-z0-9._@-]*)(?: \(\d+\))?\.log$');

  static Future<SavedLog?> of(File file) async {
    final parts = _name.firstMatch(nameOf(file));
    if (parts == null) return null;
    final FileStat(:type, :modified, :size) = await file.stat();
    if (type != FileSystemEntityType.file || (size == 0 && !SessionLog.isRecording(file))) return null;
    int part(int i) => int.parse(parts.group(i)!);
    return SavedLog(
      file: file,
      address: parts.group(7)!,
      startedAt: DateTime(part(1), part(2), part(3), part(4), part(5), part(6)),
      writtenAt: modified,
      size: size,
      connections: await _connectionsOf(file),
      note: await readLogNote(file),
    );
  }

  static Future<Set<String>?> _connectionsOf(File file) async {
    try {
      return {...await SessionLog.connectionsOf(file).readAsLines()};
    } on FileSystemException {
      return null;
    }
  }

  static String nameOf(File file) => file.path.substring(file.path.lastIndexOf(Platform.pathSeparator) + 1);

  final File file;
  final String address;
  final DateTime startedAt;
  final DateTime writtenAt;
  final int size;
  final Set<String>? connections;
  final LogNote note;

  String get name => nameOf(file);
  bool get recording => SessionLog.isRecording(file);

  static const _clockSlack = Duration(seconds: 2);

  bool covers(DateTime at) => !at.isBefore(startedAt) && (recording || !at.isAfter(writtenAt.add(_clockSlack)));
}

class SessionLogs {
  const SessionLogs({this.folder = sessionLogsDirectory});

  final Future<Directory> Function() folder;

  static const shownAtMost = 5 * 1024 * 1024;
  static const _longestShownLine = 2000;

  Future<SessionLog> start(String label, DateTime at) async => SessionLog.open(await folder(), label, at);

  Future<List<SavedLog>> saved() async {
    final dir = await folder();
    if (!await dir.exists()) return const [];
    return [
      await for (final entry in dir.list(followLinks: false))
        if (entry is File) ?await SavedLog.of(entry),
    ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  }

  Future<int> delete(Iterable<SavedLog> logs) async {
    var left = 0;
    for (final log in logs) {
      try {
        if (log.recording) {
          left++;
          continue;
        }
        await _deleteIfThere(log.file);
        await _deleteIfThere(SessionLog.connectionsOf(log.file));
        await _deleteIfThere(logNoteFile(log.file));
      } on FileSystemException {
        left++;
      }
    }
    return left;
  }

  static Future<void> _deleteIfThere(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      return;
    }
  }

  Future<void> deleteOlderThan(int? days, DateTime now) async {
    if (days == null) return;
    final oldest = now.subtract(Duration(days: days));
    await delete(
      (await saved()).where((log) => !log.recording && !log.note.bookmarked && log.writtenAt.isBefore(oldest)),
    );
  }

  Future<void> deleteFolder() async {
    final dir = await folder();
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Stream<(SavedLog, String)> containing(String text, List<SavedLog> logs) =>
      _matchAfterEachPiece(text.trim().toLowerCase(), logs).where((match) => match != null).cast();

  static const _before = 60, _after = 160;

  static Stream<(SavedLog, String)?> _matchAfterEachPiece(String wanted, List<SavedLog> logs) async* {
    if (wanted.isEmpty) return;
    for (final log in logs) {
      try {
        var earlier = '';
        await for (final piece in _textOf(log.file)) {
          final text = earlier + piece;
          final folded = text.toLowerCase();
          final at = folded.indexOf(wanted);
          if (at >= 0) {
            yield (log, _around(folded.length == text.length ? text : folded, at, wanted.length));
            break;
          }
          earlier = text.substring(max(0, text.length - wanted.length - _before));
          yield null;
        }
      } on FileSystemException {
        continue;
      }
    }
  }

  static String _around(String text, int at, int length) {
    final lineEnd = text.indexOf('\n', at);
    final start = max(at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1, at - _before);
    final end = min(lineEnd < 0 ? text.length : lineEnd, at + length + _after);
    return _withoutHalfCharacters(text.substring(start, end)).trim();
  }

  static String _withoutHalfCharacters(String text) => utf8.decode(utf8.encode(text));

  static Stream<String> _textOf(File file, [int from = 0]) =>
      file.openRead(from).transform(const Utf8Decoder(allowMalformed: true));

  Future<({String text, bool cut})> read(SavedLog log) async {
    final size = await log.file.length();
    final cut = size > shownAtMost;
    var text = await _textOf(log.file, cut ? size - shownAtMost : 0).join();
    if (cut) text = text.substring(text.indexOf('\n') + 1);
    return (text: text.split('\n').map(_folded).join('\n'), cut: cut);
  }

  static String _folded(String line) {
    if (line.length <= _longestShownLine) return line;
    final characters = line.runes.toList();
    return [
      for (var i = 0; i < characters.length; i += _longestShownLine)
        String.fromCharCodes(characters, i, min(i + _longestShownLine, characters.length)),
    ].join('\n');
  }
}

class LogOwners {
  LogOwners(this._vault) {
    void known(HostEntry host, String label) =>
        _hosts.putIfAbsent(SessionLog.addressInName(label), () => (host, label));
    for (final host in _vault.hosts) {
      known(host, withInheritedAddress(_vault, host).label);
      if (host.telnet != null) known(host, withInheritedAddress(_vault, host.overTelnet).label);
    }
    for (final connection in _vault.history) {
      final host = _vault.entry<HostEntry>(connection.hostId);
      if (host != null) known(host, connection.label);
      (_connections[SessionLog.addressInName(connection.label)] ??= []).add(connection);
    }
  }

  final Vault _vault;
  final _hosts = <String, (HostEntry, String)>{};
  final _connections = <String, List<ConnectionLogEntry>>{};
  final _found = <String, HostEntry?>{};

  HostEntry? hostOf(SavedLog log) => _found.putIfAbsent(log.name, () {
    final during = (_connections[log.address] ?? const []).where(
      (connection) => log.connections?.contains(connection.id) ?? log.covers(connection.startedAt),
    );
    return during.map((connection) => _vault.entry<HostEntry>(connection.hostId)).nonNulls.firstOrNull ??
        _hosts[log.address]?.$1;
  });

  String addressOf(SavedLog log) => _connections[log.address]?.first.label ?? _hosts[log.address]?.$2 ?? log.address;

  SavedLog? logOf(ConnectionLogEntry connection, List<SavedLog> newestFirst) {
    final own = newestFirst.where((log) => log.connections?.contains(connection.id) ?? false).firstOrNull;
    if (own != null || _wasElsewhere(connection) || _neverOpened(connection)) return own;
    final address = SessionLog.addressInName(connection.label);
    return newestFirst
        .where((log) => log.connections == null && log.address == address && log.covers(connection.startedAt))
        .firstOrNull;
  }

  bool _wasElsewhere(ConnectionLogEntry connection) {
    final here = _vault.account?.deviceName;
    return connection.device != null && here != null && connection.device != here;
  }

  static bool _neverOpened(ConnectionLogEntry connection) =>
      connection.failed &&
      (connection.endedAt?.difference(connection.startedAt) ?? Duration.zero) < const Duration(milliseconds: 100);
}
