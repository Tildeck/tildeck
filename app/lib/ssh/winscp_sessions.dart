import 'dart:convert';

import '../vault/imported_host.dart';
import 'putty_sessions.dart';

final _section = RegExp(r'^\[Sessions\\(.+)\]$', caseSensitive: false);

bool looksLikeWinScp(String text) => const LineSplitter().convert(text).any((line) => _section.hasMatch(line.trim()));

ImportFound parseWinScp(String text, {String Function(List<int> bytes) decodeLocal = latin1Text}) {
  final sessions = <String, Map<String, String>>{};
  Map<String, String>? current;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      final section = _section.firstMatch(line);
      current = section == null ? null : sessions[unmunged(section[1]!, decodeLocal)] = {};
      continue;
    }
    final equals = line.indexOf('=');
    if (current != null && equals > 0) {
      current[line.substring(0, equals)] = unmunged(line.substring(equals + 1), decodeLocal);
    }
  }
  return hostsOfSessions({SessionProgram.winScp: sessions});
}
