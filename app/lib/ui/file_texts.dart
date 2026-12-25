import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;

import '../files/folder_browser.dart';
import '../l10n/app_localizations.dart';
import '../files/entry.dart';
import '../files/transfers.dart';
import '../ssh/reconnection.dart';
import '../ssh/ssh_connector.dart' show ConnectProblem;
import 'terminal_panel.dart' show connectProblemText;

String fileProblemText(AppLocalizations t, FileProblem problem) => switch (problem) {
  FileProblem.noSftp => t.fileErrorNoSftp,
  FileProblem.denied => t.fileErrorDenied,
  FileProblem.notFound => t.fileErrorNotFound,
  FileProblem.exists => t.fileErrorExists,
  FileProblem.disconnected => t.fileErrorDisconnected,
  FileProblem.failed => t.fileErrorFailed,
  FileProblem.tooLarge => t.fileErrorTooLarge,
  FileProblem.notText => t.fileErrorNotText,
  FileProblem.changed => t.fileErrorChanged,
  FileProblem.localDenied => t.fileErrorLocalDenied,
  FileProblem.noSpace => t.fileErrorNoSpace,
  FileProblem.notEncodable => t.fileErrorNotEncodable,
  FileProblem.folderAccessLost => t.fileErrorFolderAccessLost,
  FileProblem.badName => t.fileErrorBadName,
  FileProblem.notRegular => t.fileErrorNotRegular,
  FileProblem.oldCharacterSet => t.fileErrorOldCharacterSet,
  FileProblem.fileInTheWay => t.fileErrorInTheWay,
  FileProblem.changedMeanwhile => t.fileErrorChangedMeanwhile,
};

String reconnectionText(AppLocalizations t, Reconnection reconnection) => switch (reconnection.waiting) {
  null => t.statusConnecting,
  final seconds =>
    '${connectProblemText(t, reconnection.problem ?? ConnectProblem.disconnected)} '
        '${t.reconnectingIn(seconds, reconnection.attempt)}',
};

String reconnectingShort(AppLocalizations t, Reconnection reconnection) => switch (reconnection.waiting) {
  null => t.statusConnecting,
  final seconds => t.statusReconnecting(seconds),
};

String? browserProblemText(AppLocalizations t, FolderBrowser browser) =>
    switch ((browser.connectProblem, browser.problem)) {
      (final connect?, _) => connectProblemText(t, connect),
      (_, final problem?) => fileProblemText(t, problem),
      _ => null,
    };

String formatSize(int bytes, String locale) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var n = bytes.toDouble();
  var unit = 0;
  while (n >= 1024 && unit < units.length - 1) {
    n /= 1024;
    unit++;
  }
  final number = NumberFormat(unit == 0 ? '0' : '0.#', locale).format(n);
  return '$number ${units[unit]}';
}

String ltr(String value) => '\u2066$value\u2069';

String joinedNames(Iterable<String> names) => [for (final name in names) '\u2068$name\u2069'].join(', ');

String formatDate(DateTime at, String locale) => DateFormat.yMMMd(locale).add_Hm().format(at);

String formatTimeLeft(AppLocalizations t, Duration left) => switch (left) {
  _ when left.inMinutes < 1 => t.timeLeftSeconds(left.inSeconds),
  _ when left.inHours < 1 => t.timeLeftMinutes((left.inSeconds / 60).ceil()),
  _ => t.timeLeftHours(left.inHours, left.inMinutes % 60),
};

String localeOf(BuildContext context) => Localizations.localeOf(context).toLanguageTag();

TextAlign startOf(BuildContext context) =>
    Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left;

Future<String?> problemWithResult(AppLocalizations t, Transfer transfer, Future<bool> Function() use) async {
  try {
    if (await transfer.to.info(transfer.result!) == null) return t.transferResultGone(transfer.name);
    return await use() ? null : t.noProgramOpens(transfer.name);
  } catch (e) {
    return switch (problemOf(e)) {
      FileProblem.notFound => t.transferResultGone(transfer.name),
      FileProblem.failed => t.fileErrorLocalDenied,
      final problem => fileProblemText(t, problem),
    };
  }
}
