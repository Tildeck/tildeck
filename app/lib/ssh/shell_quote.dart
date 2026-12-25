import 'dart:convert';

import '../local/local_shell.dart' show LocalShellKind;

final _plain = RegExp(r'^[\p{L}\p{N}_@%+=:,./-]+$', unicode: true);
final _plainOnWindows = RegExp(r'^[\p{L}\p{N}_.:\\/+-]+$', unicode: true);
final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');
final _notInEscapes = RegExp(r"[\x00-\x1f\x7f-\x9f'\\]");
final _powerShellQuote = RegExp('[\'\u2018\u2019\u201a\u201b]');
final _powerShellReadsInDoubleQuotes = RegExp('[\$`\u201c\u201d\u201e]');
final _unsafeInCmd = RegExp('["%^!]');
final _windowsDrive = RegExp(r'^/[A-Za-z]:');

String quoteForShell(String word) {
  if (_plain.hasMatch(word)) return word;
  if (!_control.hasMatch(word)) return "'${word.replaceAllMapped(RegExp(r"['\\]"), (found) => "'\\${found[0]}'")}'";
  final escaped = word.replaceAllMapped(
    _notInEscapes,
    (found) => [for (final byte in utf8.encode(found[0]!)) '\\${byte.toRadixString(8).padLeft(3, '0')}'].join(),
  );
  return "\$'$escaped'";
}

String quoteForPowerShell(String word) => _plainOnWindows.hasMatch(word)
    ? word
    : "'${word.replaceAllMapped(_powerShellQuote, (quote) => '${quote[0]}${quote[0]}')}'";

String quoteForCmd(String word) => _plainOnWindows.hasMatch(word) ? word : '"$word"';

bool isRemoteWindowsPath(String path) => _windowsDrive.hasMatch(path);

String quoteForRemoteWindows(String path) => quoteForCmd(
  path.substring(1).replaceAll('/', r'\').replaceAllMapped(_powerShellReadsInDoubleQuotes, (found) => '`${found[0]}'),
);

String? goToFolder(String folder, {LocalShellKind? localShell}) {
  if (_control.hasMatch(folder)) return null;
  final onWindows = RegExp(r'^[A-Za-z]:').hasMatch(folder);
  if (!onWindows && !folder.startsWith('/')) return null;
  return switch (localShell) {
    LocalShellKind.pwsh ||
    LocalShellKind.windowsPowerShell => 'cd -LiteralPath ${quoteForPowerShell(folder.replaceAll('/', r'\'))}',
    LocalShellKind.cmd when onWindows && !_unsafeInCmd.hasMatch(folder) =>
      'cd /d ${quoteForCmd(folder.replaceAll('/', r'\'))}',
    LocalShellKind.cmd || LocalShellKind.custom => null,
    _ when !onWindows => 'cd ${quoteForShell(folder)}',
    null when !_unsafeInCmd.hasMatch(folder) => 'cd ${quoteForRemoteWindows('/$folder')}',
    _ => null,
  };
}

String pathInWsl(String path) {
  final distribution = RegExp(r'^\\\\wsl(?:\$|\.localhost)\\[^\\]+', caseSensitive: false).firstMatch(path);
  if (distribution != null) {
    final inside = path.substring(distribution.end).replaceAll(r'\', '/');
    return inside.isEmpty ? '/' : inside;
  }
  if (!RegExp(r'^[A-Za-z]:').hasMatch(path)) return path;
  return '/mnt/${path[0].toLowerCase()}${path.substring(2).replaceAll(r'\', '/')}';
}

String editorCommand(String? editor, String path) {
  final chosen = editor?.trim() ?? '';
  final quoted = quoteForShell(path);
  return chosen.isEmpty ? 'sh -c \'\${EDITOR:-vi} "\$1"\' sh $quoted' : '$chosen $quoted';
}
