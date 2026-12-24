import 'dart:convert';

final _plain = RegExp(r'^[\p{L}\p{N}_@%+=:,./-]+$', unicode: true);
final _plainOnWindows = RegExp(r'^[\p{L}\p{N}_.:\\/+-]+$', unicode: true);
final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');
final _notInEscapes = RegExp(r"[\x00-\x1f\x7f-\x9f'\\]");
final _powerShellQuote = RegExp('[\'\u2018\u2019\u201a\u201b]');

String quoteForShell(String word) {
  if (_plain.hasMatch(word)) return word;
  if (!_control.hasMatch(word)) return "'${word.replaceAll("'", r"'\''")}'";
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

String pathOnRemoteWindows(String path) =>
    (RegExp(r'^/[A-Za-z]:').hasMatch(path) ? path.substring(1) : path).replaceAll('/', r'\');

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
