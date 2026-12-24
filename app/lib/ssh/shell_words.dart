class ShellWord {
  const ShellWord({
    required this.line,
    required this.text,
    required this.quote,
    required this.atHome,
    required this.before,
    required this.isRedirected,
  });

  static const _separators = {'|', '&', ';', '(', ')', '\n'};
  static const _wrappers = {'sudo', 'doas', 'time', 'nohup', 'exec', 'command', 'env', 'nice', 'watch', 'xargs'};
  static const _wrapperOptionsWithValue = {'-u', '-g', '-n', '-C', '-h', '-p', '-I', '-L'};
  static final _unquotedUnknown = RegExp(r'[$`*?\[{!#]');
  static final _assignment = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*=');
  static final _needsBackslash = RegExp(r'''[^A-Za-z0-9_@%+=:,./\-\u0080-\uffff]''');

  final String line;
  final String text;
  final String quote;
  final bool atHome;
  final List<String> before;
  final bool isRedirected;

  static ShellWord? last(String line) {
    var words = <String>[];
    final word = StringBuffer();
    var started = false, atHome = false, redirected = false, known = true;
    var quote = '';
    void finish() {
      if (started && !redirected) words.add('$word');
      if (started) redirected = false;
      word.clear();
      started = atHome = false;
      known = true;
    }

    for (var i = 0; i < line.length; i++) {
      final character = line[i];
      if (quote == "'") {
        character == "'" ? quote = '' : word.write(character);
        continue;
      }
      if (character == r'\') {
        if (++i == line.length) return null;
        final escapes = quote.isEmpty || r'"\$`'.contains(line[i]);
        word.write(escapes ? line[i] : '\\${line[i]}');
        started = true;
        continue;
      }
      if (quote == '"') {
        if (character == '"') {
          quote = '';
        } else {
          if (character == r'$' || character == '`') known = false;
          word.write(character);
        }
        continue;
      }
      switch (character) {
        case ' ' || '\t':
          finish();
        case '>' || '<':
          finish();
          redirected = true;
        case _ when _separators.contains(character):
          finish();
          words = [];
          redirected = false;
        case "'" || '"':
          quote = character;
          started = true;
        default:
          if (character == '~' && !started) atHome = true;
          if (_unquotedUnknown.hasMatch(character)) known = false;
          word.write(character);
          started = true;
      }
    }
    if (!known) return null;
    return ShellWord(
      line: line,
      text: '$word',
      quote: quote,
      atHome: atHome,
      before: _command(words),
      isRedirected: redirected,
    );
  }

  static List<String> _command(List<String> words) {
    var at = 0;
    var wrapped = false;
    while (at < words.length) {
      final word = words[at];
      if (_wrappers.contains(word)) {
        wrapped = true;
      } else if (wrapped && word.startsWith('-')) {
        if (_wrapperOptionsWithValue.contains(word)) at++;
      } else if (!_assignment.hasMatch(word)) {
        break;
      }
      at++;
    }
    return at < words.length ? words.sublist(at) : const [];
  }

  String completedWith(String rest, {required bool isWhole}) =>
      '$line${switch (quote) {
        "'" => rest.replaceAll("'", r"'\''"),
        '"' => rest.replaceAllMapped(RegExp(r'["$`\\]'), (m) => '\\${m[0]}').replaceAll('!', r'"\!"'),
        _ => rest.replaceAllMapped(_needsBackslash, (m) => '\\${m[0]}'),
      }}${isWhole ? quote : ''}';
}
