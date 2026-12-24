/// Autocomplete for a shell: suggestions from the server's own history,
/// read over a separate exec channel and never stored here, and from the
/// user's snippets. The line being typed is followed only to filter the
/// suggestions; it is kept in memory and forgotten at Enter.
library;

import '../vault/models.dart' show SnippetEntry;

/// Reads the server's history files. Any failure (a server that refuses
/// exec channels, a shell without history) just means no suggestions.
const historyCommand =
    r'cat ~/.bash_history ~/.zsh_history ~/.local/share/fish/fish_history 2>/dev/null | tail -n 3000';

/// The most commands kept from the history.
const maxHistory = 2000;

/// Commands from bash, zsh (extended `: 1700000000:0;command` lines), and
/// fish (`- cmd: command` lines) history, newest last, without duplicates
/// (a repeated command keeps its newest place).
List<String> parseHistory(String text) {
  final commands = <String>[];
  for (final raw in text.split(RegExp(r'\r?\n'))) {
    var line = raw;
    final zsh = RegExp(r'^: \d+:\d+;').firstMatch(line);
    if (zsh != null) line = line.substring(zsh.end);
    if (line.startsWith('- cmd: ')) line = line.substring(7);
    if (line.startsWith('  when: ') || line.startsWith('  paths:') || line.startsWith('    - ')) continue;
    line = line.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    commands.add(line);
  }
  final seen = <String>{};
  final newestFirst = <String>[];
  for (final c in commands.reversed) {
    if (seen.add(c)) newestFirst.add(c);
    if (newestFirst.length == maxHistory) break;
  }
  return newestFirst.reversed.toList();
}

class Suggestion {
  const Suggestion(this.command, {this.snippet});

  final String command;

  final SnippetEntry? snippet;
}

List<Suggestion> suggest(
  String typed,
  List<String> history, {
  Iterable<SnippetEntry> snippets = const [],
  int limit = 6,
}) {
  final needle = typed.trimLeft();
  if (needle.length < 2) return const [];
  final lower = needle.toLowerCase();
  final out = <Suggestion>[];
  final seen = <String>{needle};
  void add(Suggestion s) {
    if (out.length < limit && seen.add(s.command)) out.add(s);
  }

  void addSnippets(bool Function(String text) matches) {
    for (final s in snippets) {
      if (matches(s.name.toLowerCase()) || matches(s.command.toLowerCase())) add(Suggestion(s.command, snippet: s));
    }
  }

  addSnippets((text) => text.startsWith(lower));
  for (final c in history.reversed) {
    if (c.startsWith(needle)) add(Suggestion(c));
  }
  addSnippets((text) => text.contains(lower));
  for (final c in history.reversed) {
    if (c.toLowerCase().contains(lower)) add(Suggestion(c));
  }
  return out;
}

/// Follows what is being typed on the current shell line, from the bytes
/// the terminal sends. Anything it cannot follow (arrow keys, history
/// recall, completion) makes the line unknown until Enter, and an unknown
/// line gets no suggestions.
class LineTracker {
  String _line = '';
  bool _known = true;
  int _number = 0;

  /// Told each known line when Enter is pressed.
  void Function(String line)? onEnter;

  int get number => _number;

  /// The line as typed, or null when it is not known.
  String? get line => _known ? _line : null;

  void reset() {
    _number++;
    _line = '';
    _known = true;
  }

  void feed(String data) {
    for (final rune in data.runes) {
      switch (rune) {
        case 0x0d || 0x0a: // Enter
          if (_known) onEnter?.call(_line);
          reset();
        case 0x7f || 0x08: // Backspace
          if (_line.isNotEmpty) _line = String.fromCharCodes(_line.runes.toList()..removeLast());
        case 0x15 || 0x03: // Ctrl+U clears the line, Ctrl+C abandons it
          reset();
        case 0x09 || 0x1b: // Tab completion and escape sequences change it unseen
          _known = false;
        default:
          if (rune >= 0x20) {
            _line += String.fromCharCode(rune);
          } else {
            _known = false;
          }
      }
    }
  }
}

String completionInput(String typed, String command) =>
    command.startsWith(typed) ? command.substring(typed.length) : '${eraseInput(typed)}$command';

String eraseInput(String typed) => '\x7f' * typed.runes.length;

final _passwordPrompt = RegExp(
  r'(password|passphrase|passcode|passwort|mot de passe|contrase\u00f1a|senha|wachtwoord|parola|\u043f\u0430\u0440\u043e\u043b\u044c)[^:\uff1a]{0,60}[:\uff1a]$',
  caseSensitive: false,
  unicode: true,
);

bool isPasswordPrompt(String line) => _passwordPrompt.hasMatch(line.trimRight());
