import 'autocomplete.dart';
import 'server_lookup.dart';
import 'shell_words.dart';

enum ValueKind { gitBranch, gitRef, unit, userUnit, dockerContainer, podmanContainer }

typedef _Value = ({String name, String description});

ValueKind? valueKindOf(ShellWord word) {
  if (word.isRedirected || word.before.length < 2 || word.text.startsWith('-')) return null;
  final [command, ...rest] = word.before;
  final given = rest.where((part) => !part.startsWith('-')).toList();
  final afterOption = rest.last.startsWith('-') && !_flagsWithoutValue.contains(rest.last);
  switch (command) {
    case 'git' when !rest.contains('--'):
      final sub = given.firstOrNull;
      if (_refCommands.contains(sub)) return ValueKind.gitRef;
      if (_branchCommands.contains(sub) && given.length == 1) return ValueKind.gitBranch;
      if (_remoteCommands.contains(sub) && given.length == 2) return ValueKind.gitBranch;
    case 'systemctl' when _unitCommands.contains(given.firstOrNull) && !afterOption:
      return rest.contains('--user') ? ValueKind.userUnit : ValueKind.unit;
    case 'journalctl' when const {'-u', '--unit', '-fu'}.contains(rest.last):
      return ValueKind.unit;
    case 'journalctl' when rest.last == '--user-unit':
      return ValueKind.userUnit;
    case 'docker' || 'podman':
      final sub = given.firstOrNull == 'container' ? given.sublist(1) : given;
      final takesOne = _oneContainer.contains(sub.firstOrNull) && sub.length == 1;
      if (afterOption || !(takesOne || _containers.contains(sub.firstOrNull))) return null;
      return command == 'docker' ? ValueKind.dockerContainer : ValueKind.podmanContainer;
  }
  return null;
}

const _branchCommands = {'checkout', 'switch'};
const _refCommands = {'merge', 'rebase', 'branch', 'log', 'diff', 'reset', 'cherry-pick', 'show'};
const _remoteCommands = {'push', 'pull', 'fetch'};
const _unitCommands = {
  'start',
  'stop',
  'restart',
  'reload',
  'try-restart',
  'reload-or-restart',
  'status',
  'show',
  'cat',
  'edit',
  'enable',
  'disable',
  'mask',
  'unmask',
  'is-active',
  'is-enabled',
  'is-failed',
  'reset-failed',
  'kill',
};
const _oneContainer = {'exec', 'logs', 'attach', 'port', 'top', 'rename'};
const _containers = {
  'start',
  'stop',
  'restart',
  'rm',
  'kill',
  'inspect',
  'stats',
  'pause',
  'unpause',
  'wait',
  'update',
};
const _flagsWithoutValue = {
  '--now',
  '--user',
  '--no-pager',
  '--no-block',
  '--runtime',
  '-l',
  '--full',
  '-a',
  '--all',
  '-q',
  '--quiet',
  '-f',
  '--follow',
  '--force',
  '-t',
  '--timestamps',
  '--details',
  '-i',
  '--interactive',
  '--tty',
  '-it',
  '-ti',
  '-d',
  '--detach',
  '-v',
  '--volumes',
  '--no-stream',
  '--no-trunc',
  '--privileged',
  '-s',
  '--size',
};

class ArgumentValues {
  ArgumentValues({required RunOnServer run, required void Function() changed})
    : _lookups = {for (final kind in ValueKind.values) kind: ServerLookup(run: run, changed: changed)};

  final Map<ValueKind, ServerLookup<String?>> _lookups;

  void close() {
    for (final lookup in _lookups.values) {
      lookup.close();
    }
  }

  List<Suggestion> suggest(
    ShellWord word, {
    required String? shellFolder,
    required int lineNumber,
    bool mayAsk = true,
  }) {
    final kind = valueKindOf(word);
    if (kind == null) return const [];
    final lines = switch (kind) {
      ValueKind.gitBranch || ValueKind.gitRef when shellFolder != null => _lookups[kind]!.lines(
        shellFolder,
        "sh -c 'IFS= read -r folder; echo ${ServerLookup.mark}; cd \"\$folder\" && $_branches'",
        input: '$shellFolder\n',
        mayAsk: mayAsk,
      ),
      ValueKind.gitBranch || ValueKind.gitRef => _lookups[kind]!.lines(
        '$lineNumber',
        "sh -c '${goToTheShell()}echo ${ServerLookup.mark}; $_branches'",
        mayAsk: mayAsk,
      ),
      ValueKind.unit => _lookups[kind]!.lines(null, "sh -c 'echo ${ServerLookup.mark}; ${_units('')}'", mayAsk: mayAsk),
      ValueKind.userUnit => _lookups[kind]!.lines(
        null,
        "sh -c 'export XDG_RUNTIME_DIR=\"\${XDG_RUNTIME_DIR:-/run/user/\$(id -u)}\"; "
        "echo ${ServerLookup.mark}; ${_units('--user ')}'",
        mayAsk: mayAsk,
      ),
      ValueKind.dockerContainer => _lookups[kind]!.lines(null, _containersOf('docker'), mayAsk: mayAsk),
      ValueKind.podmanContainer => _lookups[kind]!.lines(null, _containersOf('podman'), mayAsk: mayAsk),
    };
    final values = switch (kind) {
      ValueKind.gitBranch => _branchesIn(lines, withRemotes: false),
      ValueKind.gitRef => _branchesIn(lines, withRemotes: true),
      ValueKind.unit || ValueKind.userUnit => _unitsIn(lines),
      ValueKind.dockerContainer || ValueKind.podmanContainer => lines.map(_split),
    };
    final seen = {...word.before.skip(1)};
    return [
      for (final (:name, :description) in values)
        if (name.startsWith(word.text) && name != word.text && seen.add(name))
          Suggestion(
            word.completedWith(name.substring(word.text.length), isWhole: true),
            kind: SuggestionKind.value,
            wordLabel: name,
            description: description,
          ),
    ];
  }

  static const _branches =
      'git --no-optional-locks for-each-ref --count=500 --sort=-committerdate '
      '--format="%(refname) %(contents:subject)" refs/heads refs/remotes 2>/dev/null';

  static String _units(String scope) =>
      'systemctl ${scope}list-units --all --full --plain --no-legend --no-pager '
      '--type=service,timer,socket,target 2>/dev/null; '
      'systemctl ${scope}list-unit-files --full --no-legend --no-pager --type=service,timer,socket 2>/dev/null';

  static String _containersOf(String program) =>
      "sh -c 'echo ${ServerLookup.mark}; $program ps --all --format \"{{.Names}} {{.Status}}\" 2>/dev/null'";

  static _Value _split(String line) {
    final at = line.indexOf(' ');
    return at < 0 ? (name: line, description: '') : (name: line.substring(0, at), description: line.substring(at + 1));
  }

  static Iterable<_Value> _branchesIn(List<String> lines, {required bool withRemotes}) sync* {
    final all = lines.map(_split).toList();
    for (final (:name, :description) in all) {
      if (name.startsWith(_heads)) yield (name: name.substring(_heads.length), description: description);
    }
    for (final (:name, :description) in all) {
      if (!name.startsWith(_remotes) || name.endsWith('/HEAD')) continue;
      final remote = name.substring(_remotes.length);
      yield (name: withRemotes ? remote : remote.substring(remote.indexOf('/') + 1), description: description);
    }
  }

  static const _heads = 'refs/heads/';
  static const _remotes = 'refs/remotes/';

  static final _mark = RegExp(r'^[^\w-]+');
  static final _spaces = RegExp(r'\s+');

  static Iterable<_Value> _unitsIn(List<String> lines) sync* {
    for (final line in lines) {
      final [unit, state, ...rest] = [...line.replaceFirst(_mark, '').trim().split(_spaces), ''];
      if (!unit.contains('.') || unit.contains('@.')) continue;
      final isLoaded = rest.length > 3;
      final name = unit.endsWith('.service') ? unit.substring(0, unit.length - '.service'.length) : unit;
      final about = isLoaded ? [rest[1], rest.skip(2).join(' ').trim()] : [state];
      yield (name: name, description: about.where((part) => part.isNotEmpty).join(' \u00b7 '));
    }
  }
}
