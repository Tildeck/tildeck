import 'dart:async';

import '../database/database_connection.dart';
import '../database/docker_databases.dart';
import '../files/entry.dart' show FileProblemException;
import '../l10n/app_localizations.dart';
import '../ssh/ssh_connector.dart';
import 'file_texts.dart';
import 'terminal_panel.dart' show connectProblemText;

String databaseErrorText(AppLocalizations t, Object error) => switch (error) {
  DatabaseException(:final problem, :final detail) => _withDetail(_databaseProblemText(t, problem), detail),
  DockerException(:final trouble, :final message) => switch (trouble) {
    DockerTrouble.notAllowed => t.dockerNotAllowed,
    DockerTrouble.elsewhere => t.dockerElsewhere,
    DockerTrouble.failed => _withDetail(t.dockerUnavailable, message),
  },
  ConnectException(:final problem, via: null) => connectProblemText(t, problem),
  ConnectException(:final problem, :final via?) => t.errConnVia(via, connectProblemText(t, problem)),
  FileProblemException(:final problem) => fileProblemText(t, problem),
  TimeoutException() => t.errConnTimeout,
  _ => t.errConnDisconnected,
};

String _withDetail(String text, String detail) => detail.isEmpty ? text : '$text\n${ltr(detail)}';

String _databaseProblemText(AppLocalizations t, DatabaseProblem problem) => switch (problem) {
  DatabaseProblem.disconnected => t.errConnDisconnected,
  DatabaseProblem.forwardingOff => t.databaseForwardingOff,
  DatabaseProblem.noFreeChannel => t.databaseNoChannel,
  DatabaseProblem.unreachable => t.databaseUnreachable,
  DatabaseProblem.noAddress => t.databaseNoAddress,
  DatabaseProblem.timeout => t.databaseTimeout,
  DatabaseProblem.refused => t.databaseRefused,
  DatabaseProblem.cutOff => t.databaseCutOff,
  DatabaseProblem.stopFailed => t.databaseStopFailed,
  DatabaseProblem.copyUnsupported => t.databaseCopyUnsupported,
  DatabaseProblem.signInUnsupported => t.databaseSignInUnsupported,
};

final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');

String visibleValue(String value, {int longest = 300}) {
  final start = value.length <= longest ? value : String.fromCharCodes(value.runes.take(longest));
  final cut = start.length < value.length ? '\u2026' : '';
  return start.replaceAllMapped(_controls, (match) => _symbols[match[0]] ?? '\ufffd') + cut;
}

const _symbols = {'\n': '\u21b5', '\r': '', '\t': '\u21e5'};

String asTabSeparated(Iterable<Iterable<String?>> rows) => [
  for (final row in rows) [for (final value in row) _forTabs(value ?? '')].join('\t'),
].join('\n');

String _forTabs(String value) => value.contains(RegExp('[\t\r\n"]')) ? '"${value.replaceAll('"', '""')}"' : value;

List<String?> shownRow(ResultTable table, int row) => [
  for (final (column, value) in table.rows[row].indexed) table.isCut(row, column) ? '$value\u2026' : value,
];
