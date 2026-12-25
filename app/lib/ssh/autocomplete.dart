import 'dart:math';

import '../vault/models.dart' show SnippetEntry;

/// Reads the server's history files. Any failure (a server that refuses
/// exec channels, a shell without history) just means no suggestions.
const historyCommand =
    r'cat ~/.bash_history ~/.zsh_history ~/.local/share/fish/fish_history 2>/dev/null | tail -n 3000';

/// The most commands kept from the history.
const maxHistory = 2000;

const shortestTyped = 2;

List<String> parseHistory(String text) {
  final commands = <String>[];
  for (final raw in text.split(RegExp(r'[\r\n]+'))) {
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

enum SuggestionKind { command, snippet, file, folder, option, value }

class Suggestion {
  const Suggestion(this.command, {this.kind = SuggestionKind.command, this.snippet, this.wordLabel, this.description});

  final String command;
  final SuggestionKind kind;
  final SnippetEntry? snippet;
  final String? wordLabel;
  final String? description;

  String get label => wordLabel ?? command;
}

List<Suggestion> suggest(
  String typed,
  List<String> commands, {
  Iterable<SnippetEntry> snippets = const [],
  List<Suggestion> words = const [],
  int limit = 6,
}) {
  final needle = typed.trimLeft();
  if (needle.length < shortestTyped) return const [];
  final lower = needle.toLowerCase();
  final out = <Suggestion>[];
  final seen = <String>{typed, needle};
  void add(Suggestion s, int limit) {
    if (out.length < limit && seen.add(s.command)) out.add(s);
  }

  void addCommands(bool Function(String text) matches, int limit) {
    for (final s in snippets) {
      if (!matches(s.name) && !matches(s.command)) continue;
      add(Suggestion(s.command, kind: SuggestionKind.snippet, snippet: s), limit);
    }
    for (final c in commands.reversed) {
      if (matches(c)) add(Suggestion(c), limit);
    }
  }

  bool starts(String text) => text.toLowerCase().startsWith(lower);
  if (words.isNotEmpty) {
    addCommands(starts, max(limit ~/ 2, limit - words.length));
    for (final word in words) {
      add(word, limit);
    }
  }
  addCommands(starts, limit);
  addCommands((text) => text.toLowerCase().contains(lower), limit);
  return out;
}

class LineTracker {
  static const maxLength = 1000;

  static const _ctrlC = 0x03;
  static const _backspace = 0x08;
  static const _newLine = 0x0a;
  static const _ctrlL = 0x0c;
  static const _enter = 0x0d;
  static const _ctrlU = 0x15;
  static const _delete = 0x7f;

  final _runes = <int>[];
  bool _known = true;
  int _number = 0;

  int get number => _number;

  /// The line as typed, or null when it is not known.
  String? get line => _known ? String.fromCharCodes(_runes) : null;

  void reset() {
    _number++;
    _runes.clear();
    _known = true;
  }

  void feed(String data) {
    for (final rune in data.runes) {
      switch (rune) {
        case _enter || _newLine:
          reset();
        case _delete || _backspace:
          if (_runes.isNotEmpty) _runes.removeLast();
        case _ctrlU || _ctrlC:
          reset();
        case _ctrlL:
          break;
        default:
          if (rune >= 0x20 && _runes.length < maxLength) {
            _runes.add(rune);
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
