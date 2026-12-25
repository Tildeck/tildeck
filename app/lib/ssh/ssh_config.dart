import '../vault/imported_host.dart';
import '../vault/models.dart' show ForwardKind;

class _Block {
  _Block(this.patterns, {this.within});

  final List<String> patterns;
  final _Block? within;
  final options = <String, List<String>>{};

  _Block continued() => _Block(patterns, within: within);

  bool matches(String name) {
    if (within?.matches(name) == false) return false;
    var matched = false;
    for (final pattern in patterns) {
      final negated = pattern.startsWith('!');
      if (matchesGlob(negated ? pattern.substring(1) : pattern, name)) {
        if (negated) return false;
        matched = true;
      }
    }
    return matched;
  }
}

bool matchesGlob(String pattern, String name) {
  final wanted = pattern.toLowerCase(), text = name.toLowerCase();
  var at = 0, next = 0, afterStar = -1, starTook = 0;
  while (at < text.length) {
    if (next < wanted.length && wanted[next] == '*') {
      afterStar = ++next;
      starTook = at;
    } else if (next < wanted.length && (wanted[next] == '?' || wanted[next] == text[at])) {
      next++;
      at++;
    } else if (afterStar >= 0) {
      next = afterStar;
      at = ++starTook;
    } else {
      return false;
    }
  }
  return wanted.substring(next).replaceAll('*', '').isEmpty;
}

typedef IncludedFiles = Future<List<String>?> Function(String path);

Future<List<String>?> _noFiles(String path) async => null;

Future<ImportFound> readSshConfig(String text, {IncludedFiles included = _noFiles, String? defaultKeyFile}) async {
  final reader = _Reader(included, defaultKeyFile);
  await reader.read(text, _Block(['*']), depth: 0);
  return ImportFound(hosts: reader.hosts(), unusable: reader.unusable);
}

class _Reader {
  _Reader(this.included, this.defaultKeyFile);

  static const _deepestInclude = 16;

  final IncludedFiles included;
  final String? defaultKeyFile;
  final blocks = <_Block>[];
  final unusable = <Unusable>[];

  Future<void> read(String text, _Block start, {required int depth}) async {
    var current = start;
    var inMatch = false;
    blocks.add(current);
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final match = RegExp(r'^(\S+?)(?:\s*=\s*|\s+)(.*)$').firstMatch(line);
      if (match == null) continue;
      final keyword = match[1]!.toLowerCase();
      final value = match[2]!.trim();
      if (keyword == 'host') {
        inMatch = false;
        current = _Block(_words(value), within: start.within);
        blocks.add(current);
        continue;
      }
      if (keyword == 'match') inMatch = true;
      if (inMatch) continue;
      if (keyword == 'include') {
        for (final path in _words(value)) {
          await _include(path, current, depth: depth);
        }
        blocks.add(current = current.continued());
        continue;
      }
      current.options.putIfAbsent(keyword, () => []).add(_unquote(value));
    }
  }

  Future<void> _include(String path, _Block parent, {required int depth}) async {
    final texts = depth == _deepestInclude ? null : await included(path);
    if (texts == null) {
      unusable.add((name: path, issue: ImportIssue.includeMissing));
      return;
    }
    for (final text in texts) {
      await read(text, _Block(['*'], within: parent), depth: depth + 1);
    }
  }

  List<ImportedHost> hosts() {
    final aliases = {
      for (final block in blocks)
        for (final pattern in block.patterns)
          if (!pattern.contains(RegExp(r'[*?!]')) && block.matches(pattern)) pattern,
    };
    return [for (final alias in aliases) _host(alias)];
  }

  ImportedHost _host(String alias) {
    final matching = [
      for (final block in blocks)
        if (block.matches(alias)) block.options,
    ];
    String? first(String option) => matching.map((o) => o[option]?.first).nonNulls.firstOrNull;
    List<String> all(String option) => [for (final options in matching) ...?options[option]];
    final jumps = first('proxyjump') ?? jumpInCommand(first('proxycommand'));
    final command = first('proxycommand');
    if (jumps == null && command != null && command.toLowerCase() != 'none') {
      unusable.add((name: alias, issue: ImportIssue.proxyKind));
    }
    final keyFiles = all('identityfile');
    return ImportedHost(
      alias: alias,
      hostName: first('hostname')?.replaceAllMapped(RegExp('%([h%])'), (m) => m[1] == 'h' ? alias : '%'),
      user: first('user'),
      port: int.tryParse(first('port') ?? ''),
      identityFiles: keyFiles.isEmpty ? [?defaultKeyFile] : [...keyFiles.where((path) => path.toLowerCase() != 'none')],
      usesDefaultKey: keyFiles.isEmpty,
      agentForwarding: switch (first('forwardagent')?.toLowerCase()) {
        'yes' => true,
        'no' => false,
        _ => null,
      },
      jumps: jumps == null || jumps.toLowerCase() == 'none'
          ? const []
          : [
              for (final hop in jumps.split(','))
                if (hop.trim().isNotEmpty) hop.trim(),
            ],
      forwards: [
        for (final (option, kind) in [
          ('localforward', ForwardKind.local),
          ('remoteforward', ForwardKind.remote),
          ('dynamicforward', ForwardKind.dynamic),
        ])
          for (final value in all(option)) ?_forward(alias, kind, value),
      ],
    );
  }

  ImportedForward? _forward(String alias, ForwardKind kind, String value) {
    final words = _words(value);
    final forward = parseTunnel(kind, words.firstOrNull ?? '', words.skip(1).firstOrNull ?? '');
    if (forward == null) unusable.add((name: '$alias: $value', issue: ImportIssue.tunnel));
    return forward;
  }
}

String? jumpInCommand(String? command) {
  final words = _words(command ?? '');
  if (words.isEmpty || !RegExp(r'(^|[\\/])ssh(\.exe)?$').hasMatch(words.first)) return null;
  final rest = words.skip(1).join(' ').replaceFirst('-W %h:%p', '').replaceFirst('-q', '').trim();
  return rest.isEmpty || rest.contains(RegExp(r'\s')) || rest.startsWith('-') ? null : rest;
}

List<String> _words(String value) => [for (final m in RegExp(r'"([^"]*)"|(\S+)').allMatches(value)) m[1] ?? m[2]!];

String _unquote(String value) =>
    value.length >= 2 && value.startsWith('"') && value.endsWith('"') ? value.substring(1, value.length - 1) : value;
