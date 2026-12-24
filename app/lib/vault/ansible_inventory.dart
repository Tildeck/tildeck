import 'package:yaml/yaml.dart';

import '../ssh/ssh_config.dart' show jumpInCommand;
import 'host_folders.dart';
import 'imported_host.dart';
import 'tags.dart';

final _section = RegExp(r'^\s*\[([^\[\]\s]+)\]\s*(?:[#;].*)?$', multiLine: true);
final _sshConfigLine = RegExp(r'^\s*(?:host|match|include)\s+\S', caseSensitive: false, multiLine: true);
const _encrypted = r'$ANSIBLE_VAULT;';

bool looksLikeAnsibleInventory(String name, String text) {
  if (text.trimLeft().startsWith(_encrypted)) return true;
  if (_isYamlName(name) || _startsLikeYaml(text)) return _yamlGroups(text) != null;
  return !_sshConfigLine.hasMatch(text) && (_section.hasMatch(text) || text.contains(RegExp(r'\sansible_\w+\s*=')));
}

ImportFound parseAnsibleInventory(String text) {
  if (text.trimLeft().startsWith(_encrypted)) {
    return const ImportFound(unusable: [(name: 'Ansible', issue: ImportIssue.ansibleVault)]);
  }
  final inventory = _Inventory();
  final yaml = _yamlGroups(text);
  if (yaml == null) {
    inventory.readIni(text);
  } else {
    inventory.readYaml(yaml);
  }
  return inventory.found();
}

bool _isYamlName(String name) => name.toLowerCase().endsWith('.yml') || name.toLowerCase().endsWith('.yaml');

bool _startsLikeYaml(String text) => RegExp(r'^(?:\s*(?:#.*)?\n)*(?:---|[\w.-]+:\s*(?:#.*)?\r?\n\s+\S)').hasMatch(text);

Map<String, Object?>? _yamlGroups(String text) {
  final Object? document;
  try {
    document = loadYaml(text.replaceAll(RegExp(r'!(?:vault|vault-encrypted|unsafe)\b'), ''));
  } on YamlException {
    return null;
  }
  const keys = {'hosts', 'children', 'vars'};
  if (document is! Map || document.isEmpty) return null;
  final isInventory = document.values.every((g) => g == null || (g is Map && g.keys.every(keys.contains)));
  return isInventory ? {for (final MapEntry(:key, :value) in document.entries) '$key': value} : null;
}

class _Group {
  final hosts = <String>{};
  final children = <String>{};
  final variables = <String, String>{};
}

class _Inventory {
  final _groups = <String, _Group>{};
  final _hosts = <String, Map<String, String>>{};
  final _unusable = <Unusable>[];
  final _notFitting = <String>[];
  final _readBodies = <String, Set<Object>>{};
  final _unreadable = <(String variable, String text, ImportIssue issue), List<String>>{};

  _Group _group(String name) => _groups.putIfAbsent(name, _Group.new);

  void _addHost(String group, String pattern, Map<String, String> variables) {
    final (names, port) = _hostsAndPort(pattern);
    if (names == null || _hosts.length + names.where((n) => !_hosts.containsKey(n)).length > _mostHosts) {
      _notFitting.add(pattern);
      return;
    }
    for (final name in names) {
      _group(group).hosts.add(name);
      _hosts.putIfAbsent(name, () => {}).addAll({'ansible_port': ?port, ...variables});
    }
  }

  void readYaml(Map<String, Object?> groups) {
    void read(String name, Object? body) {
      final group = _group(name);
      if (body is! Map || !_readBodies.putIfAbsent(name, Set.identity).add(body)) return;
      for (final MapEntry(:key, :value) in _entries(body['hosts'])) {
        _addHost(name, key, _variables(value));
      }
      group.variables.addAll(_variables(body['vars']));
      for (final MapEntry(:key, :value) in _entries(body['children'])) {
        group.children.add(key);
        read(key, value);
      }
    }

    groups.forEach(read);
  }

  static Iterable<MapEntry<String, Object?>> _entries(Object? map) =>
      map is Map ? map.entries.map((e) => MapEntry('${e.key}', e.value)) : const [];

  static Map<String, String> _variables(Object? map) => {
    for (final MapEntry(:key, :value) in _entries(map))
      if (value != null && value is! Map && value is! List) key: '$value'.trim(),
  };

  void readIni(String text) {
    var group = 'ungrouped';
    var kind = '';
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) continue;
      if (_section.firstMatch(line) case final header?) {
        final parts = header[1]!.split(':');
        group = parts.first;
        kind = parts.skip(1).join(':');
        _group(group);
        continue;
      }
      switch (kind) {
        case 'children':
          final child = _words(line).first;
          _group(group).children.add(child);
          _group(child);
        case 'vars':
          final at = line.indexOf('=');
          if (at > 0) _group(group).variables[line.substring(0, at).trim()] = _unquoted(line.substring(at + 1).trim());
        default:
          final words = _words(line);
          _addHost(group, words.first, {
            for (final word in words.skip(1))
              if (word.indexOf('=') case final at when at > 0) word.substring(0, at): word.substring(at + 1),
          });
      }
    }
  }

  ImportFound found() => ImportFound(
    hosts: [for (final name in _hosts.keys) ?_host(name)],
    unusable: [
      ..._unusable,
      if (_notFitting.isNotEmpty) (name: _shortened(_notFitting), issue: ImportIssue.ansibleRange),
      for (final MapEntry(key: (variable, _, issue), value: hosts) in _unreadable.entries)
        (name: '$variable: ${_shortened(hosts)}', issue: issue),
    ],
  );

  static String _shortened(List<String> hosts) {
    const shown = 3;
    return [...hosts.take(shown), if (hosts.length > shown) '+${hosts.length - shown}'].join(', ');
  }

  ImportedHost? _host(String name) {
    final groups = _pathsTo(name);
    final variables = <String, String>{
      ...?_groups['all']?.variables,
      for (final path in [...groups]..sort((a, b) => a.length.compareTo(b.length)))
        for (final group in path) ...?_groups[group]?.variables,
      ..._hosts[name]!,
    };
    String? value(List<String> names) {
      final text = names.map((n) => variables[n]).nonNulls.where((v) => v.isNotEmpty).firstOrNull;
      if (text == null) return null;
      final issue = text.startsWith(_encrypted)
          ? ImportIssue.ansibleVault
          : text.contains('{{')
          ? ImportIssue.ansibleTemplate
          : null;
      if (issue != null) _unreadable.putIfAbsent((names.first, text, issue), () => []).add(name);
      return issue == null ? text : null;
    }

    final connection = value(['ansible_connection']) ?? 'ssh';
    if (!const {'ssh', 'smart', 'paramiko', 'paramiko_ssh', 'ansible.builtin.ssh'}.contains(connection)) {
      _unusable.add((name: '$name ($connection)', issue: ImportIssue.ansibleConnection));
      return null;
    }
    final arguments = [
      value(['ansible_ssh_common_args']),
      value(['ansible_ssh_extra_args']),
    ].nonNulls.join(' ');
    final jumps = _jumpsIn(arguments);
    if (jumps.isEmpty && arguments.contains(RegExp('ProxyCommand', caseSensitive: false))) {
      _unusable.add((name: name, issue: ImportIssue.proxyKind));
    }
    final paths = [for (final path in groups) path.join('/')];
    return ImportedHost(
      alias: name,
      hostName: value(['ansible_host', 'ansible_ssh_host']),
      user: value(['ansible_user', 'ansible_ssh_user']),
      port: int.tryParse(value(['ansible_port', 'ansible_ssh_port']) ?? ''),
      password: value(['ansible_password', 'ansible_ssh_password', 'ansible_ssh_pass']),
      identityFiles: [
        ?value(['ansible_ssh_private_key_file', 'ansible_private_key_file']),
      ],
      jumps: jumps,
      group: canonicalGroup(paths.firstOrNull ?? ''),
      tags: [for (final path in groups.skip(1)) path.last].fold(const [], withTag),
    );
  }

  List<List<String>> _pathsTo(String host) {
    final paths = <List<String>>[
      for (final MapEntry(key: name, value: group) in _groups.entries)
        if (group.hosts.contains(host) && !_implicit.contains(name)) _pathOf(name),
    ];
    final deepest = paths.fold<List<String>?>(null, (best, p) => best == null || p.length > best.length ? p : best);
    return [
      ?deepest,
      for (final path in paths)
        if (path != deepest && !deepest!.contains(path.last)) path,
    ];
  }

  static const _implicit = {'all', 'ungrouped'};

  List<String> _pathOf(String group) {
    final path = [group];
    while (true) {
      final parent = _groups.entries
          .where((g) => g.value.children.contains(path.first) && !_implicit.contains(g.key) && !path.contains(g.key))
          .firstOrNull;
      if (parent == null) return path;
      path.insert(0, parent.key);
    }
  }
}

(List<String>?, String?) _hostsAndPort(String pattern) {
  final ipv6 = RegExp(r'^\[([0-9a-fA-F:.]*:[0-9a-fA-F:.]*:[0-9a-fA-F:.]*)\](?::(\d+))?$').firstMatch(pattern);
  if (ipv6 != null && pattern.contains(RegExp(r'::|(?::[0-9a-fA-F]+){3}'))) return ([ipv6[1]!], ipv6[2]);
  final withPort = RegExp(r'^([^:\[\]]*(?:\[[^\]]*\][^:\[\]]*)*):(\d+)$').firstMatch(pattern);
  return (_expanded(withPort?[1] ?? pattern, most: _mostHosts), withPort?[2]);
}

const _mostHosts = 5000;

List<String>? _expanded(String pattern, {required int most}) {
  final range = RegExp(r'^(.*?)\[(\w+):(\w+)(?::(\d+))?\](.*)$').firstMatch(pattern);
  if (range == null) return [pattern];
  final first = range[2]!, last = range[3]!;
  final step = int.tryParse(range[4] ?? '') ?? 1;
  final from = int.tryParse(first), to = int.tryParse(last);
  final List<String>? values;
  if (from != null && to != null) {
    final width = first.startsWith('0') ? first.length : 0;
    values = _counted(from, to, step, most: most)?.map((n) => '$n'.padLeft(width, '0')).toList();
  } else if (first.length == 1 && last.length == 1) {
    values = _counted(first.codeUnitAt(0), last.codeUnitAt(0), step, most: most)?.map(String.fromCharCode).toList();
  } else {
    return [pattern];
  }
  if (values == null) return null;
  final rest = _expanded(range[5]!, most: most ~/ values.length);
  if (rest == null) return null;
  return [
    for (final value in values)
      for (final end in rest) '${range[1]}$value$end',
  ];
}

List<int>? _counted(int from, int to, int step, {required int most}) {
  if (step < 1 || from > to || (to - from) ~/ step >= most) return null;
  return [for (var n = from; n <= to; n += step) n];
}

List<String> _jumpsIn(String arguments) {
  final words = _words(arguments);
  String? option(String name) {
    for (final (i, word) in words.indexed) {
      final text = word == '-o' ? words.elementAtOrNull(i + 1) ?? '' : word.replaceFirst(RegExp('^-o'), '');
      final match = RegExp('^$name[= ](.*)\$', caseSensitive: false).firstMatch(text);
      if (match != null) return match[1]!.trim();
    }
    return null;
  }

  final at = words.indexOf('-J');
  final written =
      option('ProxyJump') ?? (at < 0 ? null : words.elementAtOrNull(at + 1)) ?? jumpInCommand(option('ProxyCommand'));
  return [
    for (final hop in (written ?? '').split(','))
      if (hop.trim().isNotEmpty && hop.trim().toLowerCase() != 'none') hop.trim(),
  ];
}

List<String> _words(String line) {
  final words = <String>[];
  final word = StringBuffer();
  var started = false;
  String? quote;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else if (ch == r'\' && quote == '"' && i + 1 < line.length && r'\"'.contains(line[i + 1])) {
        word.write(line[++i]);
      } else {
        word.write(ch);
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
      started = true;
    } else if (ch == r'\' && i + 1 < line.length) {
      word.write(line[++i]);
      started = true;
    } else if (ch == '#' && !started) {
      break;
    } else if (ch.trim().isEmpty) {
      if (started) words.add(word.toString());
      word.clear();
      started = false;
    } else {
      word.write(ch);
      started = true;
    }
  }
  if (started) words.add(word.toString());
  return words;
}

String _unquoted(String value) =>
    value.length >= 2 && value[0] == value[value.length - 1] && (value[0] == '"' || value[0] == "'")
    ? value.substring(1, value.length - 1)
    : value;
