import 'dart:convert';
import 'dart:typed_data';

import '../ssh/host_os.dart';
import '../ssh/known_hosts_file.dart';
import '../vault/imported_host.dart';
import '../vault/models.dart' show ForwardKind;
import 'indexed_db.dart';

const termiusStores = {
  'hosts',
  'groups',
  'ssh_configs',
  'ssh_config_identities',
  'ssh_identities',
  'telnet_configs',
  'telnet_config_identities',
  'keys',
  'snippets',
  'snippets_packages',
  'tags',
  'tag_hosts',
  'host_chains',
  'pf_rules',
  'known_hosts',
};

ImportFound termiusFound(StoredRows rows, {required String? Function(Uint8List sealed) open}) =>
    _Termius(rows, open).found();

typedef _Fields = Map<String, Object?>;
typedef _Config = ({int key, _Fields fields});
typedef _Host = ({String alias, String address, List<_Fields> groups, String group, _Fields fields});

class _Unreadable implements Exception {
  const _Unreadable();
}

class _SignIn {
  const _SignIn(this.identity, {this.isVisible = false, this.isWhole = true});

  final ImportedIdentity identity;
  final bool isVisible;
  final bool isWhole;
}

class _Termius {
  _Termius(this._rows, this._open);

  final StoredRows _rows;
  final String? Function(Uint8List sealed) _open;

  final _liveRows = <String, Map<int, _Fields>>{};
  final _unusable = <Unusable>[];
  final _usedKeys = <ImportedKey>{};
  var _unreadable = 0;

  late final _groups = _live('groups');
  late final _keys = _keysByRow();
  late final _signIns = _signInsByRow();
  late final _snippets = _snippetsByRow();
  late final _tagsOfHosts = _tagsByHost();
  late final _hosts = _hostsByRow();
  late final _forwardsOfHosts = _forwardsByHost();

  ImportFound found() {
    final ssh = _Protocol(this, 'ssh_config'), telnet = _Protocol(this, 'telnet_config');
    final hosts = [
      for (final MapEntry(key: row, value: host) in _hosts.entries) _host(row, host, ssh: ssh, telnet: telnet),
    ];
    final usedIdentities = {for (final host in hosts) ?host.identity};
    final looseIdentities = [
      for (final signIn in _signIns.values)
        if (signIn.isVisible && !usedIdentities.contains(signIn.identity)) signIn,
    ];
    for (final _SignIn(:identity, :isWhole) in looseIdentities) {
      if (!isWhole) _unusable.add((name: identity.name, issue: ImportIssue.signInIncomplete));
    }
    return ImportFound(
      hosts: hosts,
      identities: [for (final signIn in looseIdentities) signIn.identity],
      keys: [
        for (final key in _keys.values)
          if (!_usedKeys.contains(key)) key,
      ],
      snippets: [..._snippets.values],
      knownHosts: _knownHosts(),
      unusable: [
        ..._unusable,
        if (_unreadable > 0) (name: 'Termius ($_unreadable)', issue: ImportIssue.termiusUnreadable),
      ],
    );
  }

  Map<int, _Fields> _live(String store) => _liveRows.putIfAbsent(store, () {
    final live = <int, _Fields>{};
    for (final (:key, :fields) in _rows[store] ?? const <StoredRow>[]) {
      if (fields == null) {
        _unreadable++;
      } else if (!'${fields['status']}'.startsWith('DELETE')) {
        live[key] = fields;
      }
    }
    return live;
  });

  T? _read<T extends Object>(T? Function() record) {
    try {
      return record();
    } on _Unreadable {
      _unreadable++;
      return null;
    }
  }

  Map<int, T> _readAll<T extends Object>(String store, T? Function(_Fields fields) record) => {
    for (final MapEntry(key: row, value: fields) in _live(store).entries) row: ?_read(() => record(fields)),
  };

  String _text(_Fields fields, String name) {
    final value = fields[name];
    if (value is! String) return '';
    final sealed = _sealed(value);
    return sealed == null ? value : _open(sealed) ?? (throw const _Unreadable());
  }

  static Uint8List? _sealed(String value) {
    if (!value.startsWith('BA')) return null;
    try {
      final bytes = base64.decode(value);
      return bytes.length > 2 && bytes[0] == 4 && bytes[1] == 1 ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  static int? _rowOf(Object? reference) =>
      reference is Map && reference['local_id'] is num ? (reference['local_id'] as num).toInt() : null;

  static int? _port(Object? value) => value is num && value >= 1 && value <= 65535 ? value.toInt() : null;

  static String? _filled(String text) => text.isEmpty ? null : text;

  Map<int, ImportedKey> _keysByRow() {
    final names = UniqueNames();
    return _readAll('keys', (fields) {
      final privateKey = _text(fields, 'private_key');
      if (privateKey.trim().isEmpty) return null;
      final label = _text(fields, 'label').trim();
      return ImportedKey(
        names.of(label.isEmpty ? 'Termius' : label),
        privateKey,
        passphrase: _filled(_text(fields, 'passphrase')),
      );
    });
  }

  Map<int, _SignIn> _signInsByRow() {
    final names = UniqueNames();
    return _readAll('ssh_identities', (fields) {
      final keyRow = _rowOf(fields['ssh_key']), key = _keys[keyRow];
      final username = _text(fields, 'username').trim(), label = _text(fields, 'label').trim();
      final password = _filled(_text(fields, 'password'));
      final isVisible = fields['is_visible'] == true;
      final name = [label, username, 'Termius'].firstWhere((name) => name.isNotEmpty);
      return _SignIn(
        ImportedIdentity(isVisible ? names.of(name) : name, username: username, password: password, key: key),
        isVisible: isVisible,
        isWhole: (keyRow == null || key != null) && fields['hardware_key'] == null && fields['sshid_mode'] == null,
      );
    });
  }

  Map<int, ImportedSnippet> _snippetsByRow() {
    final packages = _readAll('snippets_packages', (fields) => _text(fields, 'label').trim());
    return _readAll('snippets', (fields) {
      final script = _text(fields, 'script');
      if (script.trim().isEmpty) return null;
      final label = _text(fields, 'label').trim();
      return ImportedSnippet(
        label.isEmpty ? script.trim().split('\n').first : label,
        script,
        folder: packages[_rowOf(fields['package'])] ?? '',
      );
    });
  }

  Map<int, List<String>> _tagsByHost() {
    final labels = _readAll('tags', (fields) => _filled(_text(fields, 'label').trim()));
    final tags = <int, List<String>>{};
    for (final link in _live('tag_hosts').values) {
      final host = _rowOf(link['host']), label = labels[_rowOf(link['tag'])];
      if (host != null && label != null) (tags[host] ??= []).add(label);
    }
    return tags;
  }

  Map<int, _Host> _hostsByRow() {
    final names = UniqueNames();
    return _readAll('hosts', (fields) {
      final address = _text(fields, 'address').trim(), label = _text(fields, 'label').trim();
      final groups = [..._groupsAbove(fields)];
      final group = groups.reversed.map((group) => _text(group, 'label').trim()).join('/');
      if (address.isEmpty) {
        _unusable.add((name: label, issue: ImportIssue.sessionKind));
        return null;
      }
      final alias = names.of(label.isEmpty ? address : label);
      return (alias: alias, address: address, groups: groups, group: group, fields: fields);
    });
  }

  Iterable<_Fields> _groupsAbove(_Fields host) sync* {
    final seen = <int>{};
    for (var row = _rowOf(host['group']); row != null && seen.add(row);) {
      final group = _groups[row];
      if (group == null) return;
      yield group;
      row = _rowOf(group['parent_group']);
    }
  }

  Map<int, List<ImportedForward>> _forwardsByHost() {
    final forwards = <int, List<ImportedForward>>{};
    for (final rule in _live('pf_rules').values) {
      final host = _rowOf(rule['host']);
      if (!_hosts.containsKey(host)) continue;
      _read(() {
        final kind = switch (_text(rule, 'pf_type')) {
          'Remote Rule' => ForwardKind.remote,
          'Dynamic Rule' => ForwardKind.dynamic,
          _ => ForwardKind.local,
        };
        final listen = _port(rule['local_port']), destination = _port(rule['remote_port']);
        final hostname = _text(rule, 'hostname').trim(), bound = _text(rule, 'bound_address').trim();
        final isDynamic = kind == ForwardKind.dynamic;
        if (listen == null || (!isDynamic && (hostname.isEmpty || destination == null))) {
          _unusable.add((name: '${_hosts[host]!.alias}: ${_text(rule, 'label')}', issue: ImportIssue.tunnel));
          return null;
        }
        return (forwards[host!] ??= [])..add((
          kind: kind,
          bindHost: bound.isEmpty ? '127.0.0.1' : bound,
          bindPort: listen,
          destHost: isDynamic ? '' : hostname,
          destPort: isDynamic ? 0 : destination!,
        ));
      });
    }
    return forwards;
  }

  KnownHostsFile? _knownHosts() {
    final lines = _readAll(
      'known_hosts',
      (fields) => '${_text(fields, 'marker')} ${_text(fields, 'hostnames')} ${_text(fields, 'key')}'.trim(),
    ).values;
    return lines.isEmpty ? null : KnownHostsFile.parse(lines.join('\n'));
  }

  ImportedHost _host(int row, _Host host, {required _Protocol ssh, required _Protocol telnet}) {
    final (:alias, :address, :groups, :group, :fields) = host;
    final hasSsh = fields['ssh_config'] != null, hasTelnet = fields['telnet_config'] != null;
    final isTelnet = hasTelnet && !hasSsh;
    final protocol = isTelnet ? telnet : ssh;
    final configs = [
      ...protocol.configsOf([fields, ...groups]),
    ];
    T? first<T extends Object>(T? Function(_Config config) setting) => configs.map(setting).nonNulls.firstOrNull;

    final signIn = first(protocol.signInOf);
    final jumps = first(protocol.chainOf)?.takeWhile((hop) => hop != row).map((hop) => _hosts[hop]?.alias) ?? const [];
    final isWayWhole = !jumps.contains(null) && configs.every((config) => config.fields['proxycommand'] == null);
    _unusable.addAll([
      if (signIn != null && !signIn.isWhole) (name: alias, issue: ImportIssue.signInIncomplete),
      if (hasSsh && hasTelnet) (name: alias, issue: ImportIssue.telnetBesideSsh),
      if (!isWayWhole) (name: alias, issue: ImportIssue.proxyKind),
    ]);
    final identity = signIn?.identity;
    if (identity?.key case final key?) _usedKeys.add(key);
    final isVisible = signIn != null && signIn.isVisible && !isTelnet;
    return ImportedHost(
      alias: alias,
      hostName: address,
      port: first((config) => _port(config.fields['port'])),
      user: identity?.username,
      password: isVisible ? null : identity?.password,
      key: isVisible ? null : identity?.key,
      identity: isVisible ? identity : null,
      jumps: jumps.contains(null) ? const [] : [...jumps.nonNulls],
      forwards: _forwardsOfHosts[row] ?? const [],
      group: group,
      tags: _tagsOfHosts[row] ?? const [],
      telnet: isTelnet,
      agentForwarding: first((config) => _flag(config, 'agent_forwarding')),
      mosh: first((config) => _flag(config, 'use_mosh')) ?? false ? true : null,
      startupSnippet: _snippets[first((config) => _rowOf(config.fields['startup_snippet']))],
      env: first((config) => protocol.environments[config.key]) ?? const {},
      backspaceIsCtrlH: const [null, '', 'default'].contains(fields['backspace']) ? null : true,
      os: HostOs.values.asNameMap()[fields['os_name']],
    );
  }

  static bool? _flag(_Config config, String name) => switch (config.fields[name]) {
    final bool value => value,
    _ => null,
  };

  Map<String, String>? _environment(_Fields config) {
    var value = config['env_variables'];
    if (value is String) {
      try {
        value = jsonDecode(_text(config, 'env_variables'));
      } on FormatException {
        return null;
      }
    }
    final variables = {
      if (value is Map)
        for (final MapEntry(:key, :value) in value.entries) '$key': '$value',
      if (value is List)
        for (final variable in value.whereType<Map<Object?, Object?>>()) '${variable['name']}': '${variable['value']}',
    };
    return variables.isEmpty ? null : variables;
  }
}

class _Protocol {
  _Protocol(this._termius, this._config);

  final _Termius _termius;
  final String _config;

  late final _configs = _termius._live('${_config}s');
  late final _identityLinks = _linked('${_config}_identities', (link) => link['identity']);
  late final environments = _termius._readAll('${_config}s', _termius._environment);
  late final _chains = _linked('host_chains', (chain) => chain['hosts_chain']);

  Map<int, Object?> _linked(String store, Object? Function(_Fields link) target) => {
    for (final link in _termius._live(store).values) ?_Termius._rowOf(link[_config]): target(link),
  };

  Iterable<_Config> configsOf(Iterable<_Fields> hostAndGroups) sync* {
    for (final fields in hostAndGroups) {
      final row = _Termius._rowOf(fields[_config]), config = _configs[row];
      if (config != null) yield (key: row!, fields: config);
    }
  }

  _SignIn? signInOf(_Config config) {
    final row = _Termius._rowOf(config.fields['identity'] ?? _identityLinks[config.key]);
    return row == null
        ? null
        : _termius._signIns[row] ?? const _SignIn(ImportedIdentity('', username: ''), isWhole: false);
  }

  List<int?>? chainOf(_Config config) {
    final hops = _chains[config.key];
    return hops is List && hops.isNotEmpty ? [for (final hop in hops) _Termius._rowOf(hop)] : null;
  }
}
