import 'dart:async';

import 'autocomplete.dart';
import 'shell_words.dart';

enum _From { root, home, shell }

typedef _Folder = ({_From from, String path});
typedef _Listing = ({List<String> names, Duration at});

class PathCompletion {
  PathCompletion({required this.run, required this.changed});

  final Future<String> Function(String command, String input) run;
  final void Function() changed;

  static const _keptFor = Duration(seconds: 15);
  static const _patience = Duration(seconds: 3);
  static const _mark = 'tildeck-folder';
  static const _maxFolders = 32;
  static const _foldersOnly = {'cd', 'pushd', 'rmdir'};
  static final _unsafeName = RegExp('[\\x00-\\x1f\\x7f-\\x9f\\ufffd\\u200e\\u200f\\u202a-\\u202e\\u2066-\\u2069]');

  final _listings = <(int?, _Folder), _Listing>{};
  final _clock = Stopwatch()..start();
  var _refused = false;
  var _looking = false;
  var _closed = false;

  void close() => _closed = true;

  List<Suggestion> suggest(ShellWord word, {required String? shellFolder, required int lineNumber}) {
    if (_refused || word.text.isEmpty || word.text.startsWith('-')) return const [];
    final isCommand = word.before.isEmpty && !word.isRedirected;
    if (isCommand && !word.text.contains('/')) return const [];
    final folder = _folderOf(word, shellFolder);
    if (folder == null) return const [];
    final names = _namesIn(folder, lineNumber);
    final typed = word.text.substring(word.text.lastIndexOf('/') + 1);
    final foldersOnly = !word.isRedirected && _foldersOnly.contains(word.before.firstOrNull);
    return [
      for (final name in names)
        if (name.startsWith(typed) &&
            name != typed &&
            (typed.startsWith('.') || !name.startsWith('.')) &&
            (!foldersOnly || name.endsWith('/')))
          Suggestion(
            word.completedWith(name.substring(typed.length), isWhole: !name.endsWith('/')),
            kind: name.endsWith('/') ? SuggestionKind.folder : SuggestionKind.file,
            wordLabel: name,
          ),
    ];
  }

  static _Folder? _folderOf(ShellWord word, String? shellFolder) {
    final path = word.text.substring(0, word.text.lastIndexOf('/') + 1);
    if (word.atHome) return path.startsWith('~/') ? (from: _From.home, path: './${path.substring(2)}') : null;
    if (path.startsWith('/')) return (from: _From.root, path: path);
    if (shellFolder == null) return (from: _From.shell, path: './$path');
    return (from: _From.root, path: shellFolder.endsWith('/') ? '$shellFolder$path' : '$shellFolder/$path');
  }

  List<String> _namesIn(_Folder folder, int lineNumber) {
    final key = (folder.from == _From.shell ? lineNumber : null, folder);
    final known = _listings[key];
    if (known == null || _clock.elapsed - known.at > _keptFor) unawaited(_look(key));
    return known?.names ?? const [];
  }

  Future<void> _look((int?, _Folder) key) async {
    if (_looking || _closed) return;
    _looking = true;
    try {
      final lines = (await run(_command(key.$2.from), '${key.$2.path}\n').timeout(_patience)).split('\n');
      final start = lines.indexWhere((line) => line.trimRight() == _mark);
      if (start < 0) {
        _refused = true;
        return;
      }
      while (_listings.length >= _maxFolders) {
        _listings.remove(_listings.keys.first);
      }
      _listings.remove(key);
      _listings[key] = (
        names: [
          for (final name in lines.skip(start + 1))
            if (name.isNotEmpty && !_unsafeName.hasMatch(name)) name,
        ],
        at: _clock.elapsed,
      );
    } catch (_) {
      _refused = true;
    } finally {
      _looking = false;
      if (!_closed) changed();
    }
  }

  static Future<String?> folderOfShell(Future<String> Function(String command, String input) run) async {
    try {
      final lines = (await run(
        "sh -c '${_goToTheShell(whileItRuns: r'cd -P /proc/$1/cwd')}echo $_mark; pwd'",
        '',
      ).timeout(_patience)).split('\n');
      final folder = lines.skipWhile((line) => line.trimRight() != _mark).elementAtOrNull(1) ?? '';
      return folder.startsWith('/') && !_unsafeName.hasMatch(folder) ? folder : null;
    } catch (_) {
      return null;
    }
  }

  static String _command(_From from) =>
      "sh -c 'IFS= read -r folder; ${switch (from) {
        _From.root => '',
        _From.home => _goHome,
        _From.shell => _goToTheShell(whileItRuns: 'false'),
      }}$_list'";

  static const _list = 'echo $_mark; ls -1ApL "\$folder" 2>/dev/null | head -n 2000';
  static const _goHome = r'cd "$HOME" || exit; ';
  static String _goToTheShell({required String whileItRuns}) =>
      r'read -r _ _ _ up _ < /proc/$PPID/stat; shells=; '
      r'for parent in $PPID $up; do '
      r'for child in $(cat /proc/$parent/task/$parent/children); do '
      r'case $(readlink /proc/$child/fd/0) in /dev/pts/*) shells="$shells $child";; esac; done; '
      r'[ -z "$shells" ] || break; done 2>/dev/null; '
      r'set -- $shells; '
      r'[ $# -eq 1 ] && read -r _ _ _ _ _ _ _ front _ < /proc/$1/stat && read -r name < /proc/$front/comm && '
      r'case $front:$name in $1:*|*:sh|*:ash|*:bash|*:dash|*:fish|*:ksh|*:zsh) cd -P /proc/$front/cwd;; *) '
      '$whileItRuns;; esac 2>/dev/null || { echo $_mark; exit; }; ';
}
