import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../vault/models.dart';
import '../vault/vault.dart';
import 'log_note.dart';

const _longestLineLeftOut = 4096;

Uint8List fromWholeLine(Uint8List text) {
  var start = 0;
  while (start < text.length && text[start] & 0xC0 == 0x80) {
    start++;
  }
  final lineEnd = text.indexOf(0x0A, start);
  return Uint8List.sublistView(text, lineEnd < 0 || lineEnd - start > _longestLineLeftOut ? start : lineEnd + 1);
}

class SyncedLogs {
  const SyncedLogs(this._vault);

  final Vault _vault;

  static const longestText = 256 * 1024;
  static const _mostDataBytes = 700 * 1024;

  List<SessionLogEntry> get all {
    final seen = <String>{};
    return [
      for (final log in _vault.sessionLogs)
        if (seen.add(log.logId)) find(log.logId)!,
    ];
  }

  Iterable<SessionLogEntry> _copiesOf(String logId) => _vault.sessionLogs.where((log) => log.logId == logId);

  SessionLogEntry? find(String logId) {
    final copies = _copiesOf(logId);
    return copies.where((log) => log.note.bookmarked).firstOrNull ?? copies.firstOrNull;
  }

  static Uint8List textOf(SessionLogEntry log) => Uint8List.fromList(gzip.decode(base64.decode(log.gzippedText)));

  static ({String gzipped, int bytes, bool cut}) endOf(Uint8List text) {
    final cut = text.length > longestText;
    final end = cut ? fromWholeLine(Uint8List.sublistView(text, text.length - longestText)) : text;
    return (gzipped: base64.encode(gzip.encode(end)), bytes: end.length, cut: cut);
  }

  Iterable<SessionLogEntry> _ofHost(String hostId) => _vault.sessionLogs.where((log) => log.hostId == hostId);

  bool wouldBeLast(String hostId, DateTime endedAt) => _ofHost(hostId).every((log) => log.endedAt.isBefore(endedAt));

  Iterable<SessionLogEntry> replaceableOf(String hostId) => _ofHost(hostId).where((log) => !log.note.bookmarked);

  Future<void> putLast(SessionLogEntry log) async {
    if (utf8.encode(jsonEncode(log.dataJson())).length > _mostDataBytes) return;
    final replaced = [for (final other in replaceableOf(log.hostId)) other.id];
    final entry = log.note.bookmarked || replaced.isEmpty ? log : log.changed(id: replaced.removeAt(0));
    await _vault.putAll([entry], deleting: replaced);
  }

  Future<void> changeNote(String logId, LogNote note) async {
    final copies = _copiesOf(logId).toList();
    bool leavesItsPlace(SessionLogEntry log) => note.bookmarked && !log.note.bookmarked;
    await _vault.putAll(
      [for (final log in copies) log.changed(note: note, id: leavesItsPlace(log) ? _vault.newId() : log.id)],
      deleting: [
        for (final log in copies)
          if (leavesItsPlace(log)) log.id,
      ],
    );
  }

  Future<void> delete(Set<String> logIds) async {
    final gone = _vault.sessionLogs.where((log) => logIds.contains(log.logId)).map((log) => log.id).toList();
    if (gone.isNotEmpty) await _vault.putAll(const [], deleting: gone);
  }

  Future<void> deleteReplaced(Set<SessionLogEntry> agreedWith) async {
    final lastOfHost = <String, SessionLogEntry>{};
    final replaced = [
      for (final log in _vault.sessionLogs)
        if (!identical(lastOfHost.putIfAbsent(log.hostId, () => log), log) || _vault.isDeletedForSure(log.hostId))
          if (!log.note.bookmarked && agreedWith.contains(log)) log.id,
    ];
    if (replaced.isNotEmpty) await _vault.putAll(const [], deleting: replaced);
  }
}
