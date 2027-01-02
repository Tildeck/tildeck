import 'autocomplete.dart';
import 'server_lookup.dart';
import 'shell_words.dart';

enum _From { root, home, shell }

typedef _Folder = ({_From from, String path});

class PathCompletion {
  PathCompletion({required RunOnServer run, required void Function() changed})
    : _lookup = ServerLookup(run: run, changed: changed);

  final ServerLookup<(int?, _Folder)> _lookup;

  static const _foldersOnly = {'cd', 'pushd', 'rmdir'};

  void close() => _lookup.close();

  List<Suggestion> suggest(
    ShellWord word, {
    required String? shellFolder,
    required int lineNumber,
    bool mayAsk = true,
  }) {
    if (_lookup.isRefused || word.text.isEmpty || word.text.startsWith('-')) return const [];
    final isCommand = word.before.isEmpty && !word.isRedirected;
    if (isCommand && !word.text.contains('/')) return const [];
    final folder = _folderOf(word, shellFolder);
    if (folder == null) return const [];
    final names = _namesIn(folder, lineNumber, mayAsk);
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

  List<String> _namesIn(_Folder folder, int lineNumber, bool mayAsk) => _lookup.lines(
    (folder.from == _From.shell ? lineNumber : null, folder),
    _command(folder.from),
    input: '${folder.path}\n',
    mayAsk: mayAsk,
  );

  static Future<String?> folderOfShell(Future<String> Function(String command, String input) run) async {
    try {
      final lines = (await run(
        "sh -c '${goToTheShell(whileItRuns: r'cd -P /proc/$1/cwd')}echo ${ServerLookup.mark}; pwd'",
        '',
      ).timeout(ServerLookup.patience)).split('\n');
      final folder = lines.skipWhile((line) => line.trimRight() != ServerLookup.mark).elementAtOrNull(1) ?? '';
      return folder.startsWith('/') && !ServerLookup.unsafe.hasMatch(folder) ? folder : null;
    } catch (_) {
      return null;
    }
  }

  static String _command(_From from) =>
      "sh -c 'IFS= read -r folder; ${switch (from) {
        _From.root => '',
        _From.home => _goHome,
        _From.shell => goToTheShell(),
      }}$_list'";

  static const _list = 'echo ${ServerLookup.mark}; ls -1ApL "\$folder" 2>/dev/null | head -n 2000';
  static const _goHome = r'cd "$HOME" || exit; ';
}
