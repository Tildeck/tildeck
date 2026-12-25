import 'dart:convert';
import 'dart:io';

import '../vault/imported_host.dart';
import '../vault/models.dart' show ForwardKind;
import 'proxy.dart';

enum SessionProgram {
  putty(r'SimonTatham\PuTTY'),
  kitty(r'9bis.com\KiTTY'),
  winScp(r'Martin Prikryl\WinSCP 2');

  const SessionProgram(this.registryPath);

  final String registryPath;

  static SessionProgram? named(String registryName) => values
      .where((program) => program.registryPath.toLowerCase().endsWith('\\${registryName.toLowerCase()}'))
      .firstOrNull;
}

Future<List<int>?> exportPuttySessions() async {
  if (!Platform.isWindows) return null;
  final dir = await Directory.systemTemp.createTemp('tildeck-sessions');
  final exported = <int>[];
  try {
    for (final program in SessionProgram.values) {
      final file = File('${dir.path}${Platform.pathSeparator}${program.name}.reg');
      final key = 'HKCU\\Software\\${program.registryPath}\\Sessions';
      final result = await Process.run('reg', ['export', key, file.path, '/y']);
      if (result.exitCode == 0) exported.addAll(await file.readAsBytes());
    }
    return exported.isEmpty ? null : exported;
  } on IOException {
    return null;
  } finally {
    await dir.delete(recursive: true);
  }
}

final _sessionKey = RegExp(r'\\(PuTTY|KiTTY|WinSCP 2)\\Sessions\\([^\\\]]+)\]', caseSensitive: false);

bool looksLikePuttyRegistry(String text) =>
    (text.startsWith('Windows Registry Editor') || text.startsWith('REGEDIT4')) && text.contains(_sessionKey);

ImportFound parsePuttyRegistry(String text, {String Function(List<int> bytes) decodeLocal = latin1Text}) =>
    hostsOfSessions(_sessions(text, decodeLocal));

typedef Sessions = Map<String, Map<String, String>>;

ImportFound hostsOfSessions(Map<SessionProgram, Sessions> programs) =>
    ImportFound.all([for (final MapEntry(:key, :value) in programs.entries) _hostsOf(key, value)]);

ImportFound _hostsOf(SessionProgram program, Sessions sessions) {
  final reader = _SessionReader();
  for (final MapEntry(key: name, value: settings) in sessions.entries) {
    if (name != 'Default Settings') reader.read(program, name, settings, sessions);
  }
  return ImportFound(hosts: reader.hosts, unusable: reader.unusable);
}

class _SessionReader {
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  final _names = UniqueNames();

  static const _fileProtocolsOverSsh = {'0', '1', '2'};

  static String? _protocol(SessionProgram program, Map<String, String> settings) => switch (program) {
    SessionProgram.winScp => _fileProtocolsOverSsh.contains(settings['FSProtocol'] ?? '1') ? 'ssh' : null,
    _ => settings['Protocol'] ?? 'ssh',
  };

  void read(SessionProgram program, String fullName, Map<String, String> settings, Sessions sessions) {
    String? text(String setting) => switch (settings[setting] ?? '') {
      '' => null,
      final value => value,
    };
    final path = program == SessionProgram.winScp ? fullName.split('/') : [fullName];
    final name = path.last;
    final protocol = _protocol(program, settings);
    final hostName = settings['HostName'] ?? '';
    if (hostName.isEmpty || (protocol != 'ssh' && protocol != 'telnet')) {
      unusable.add((name: name, issue: ImportIssue.sessionKind));
      return;
    }
    final at = hostName.lastIndexOf('@');
    final host = hostName.substring(at + 1);
    final user = text('UserName') ?? (at > 0 ? hostName.substring(0, at) : null);
    final port = int.tryParse(settings['PortNumber'] ?? '');
    final alias = _names.of(name);
    if ((text('Password') ?? text('PasswordPlain')) != null) {
      unusable.add((name: alias, issue: ImportIssue.passwordLeftOut));
    }
    final tunnel = settings['Tunnel'] == '1' ? _tunnelOf(text) : null;
    final (proxy, jump) = _proxy(alias, settings, sessions, unusable);
    final folder = text('Folder');
    hosts.add(
      ImportedHost(
        alias: alias,
        hostName: host,
        user: user,
        port: port,
        identityFiles: [?text('PublicKeyFile')],
        jumps: [?(tunnel ?? jump)],
        jumpKeyFile: tunnel == null ? null : text('TunnelPublicKeyFile'),
        proxy: proxy,
        forwards: protocol == 'ssh' ? _tunnels(alias, settings['PortForwardings'] ?? '', unusable) : const [],
        group: path.length > 1
            ? path.sublist(0, path.length - 1).join('/')
            : folder == null || folder == 'Default'
            ? ''
            : folder,
        telnet: protocol == 'telnet',
        agentForwarding: switch (settings['AgentFwd']) {
          null => null,
          final value => value == '1',
        },
      ),
    );
  }

  static String? _tunnelOf(String? Function(String setting) text) {
    final host = text('TunnelHostName');
    if (host == null) return null;
    final user = text('TunnelUserName');
    return '${user == null ? '' : '$user@'}$host:${text('TunnelPortNumber') ?? '22'}';
  }
}

String latin1Text(List<int> bytes) => latin1.decode(bytes);

Map<SessionProgram, Sessions> _sessions(String text, String Function(List<int> bytes) decodeLocal) {
  final programs = <SessionProgram, Sessions>{};
  Map<String, String>? current;
  for (final line in const LineSplitter().convert(text)) {
    if (line.startsWith('[')) {
      final key = _sessionKey.firstMatch(line);
      final program = SessionProgram.named(key?[1] ?? '');
      current = program == null ? null : (programs[program] ??= {})[unmunged(key![2]!, decodeLocal)] = {};
      continue;
    }
    final value = RegExp(r'^"((?:[^"\\]|\\.)*)"=(?:"((?:[^"\\]|\\.)*)"|dword:([0-9a-fA-F]{8}))\s*$').firstMatch(line);
    if (value == null || current == null) continue;
    current[_unescaped(value[1]!)] = value[2] != null ? _unescaped(value[2]!) : '${int.parse(value[3]!, radix: 16)}';
  }
  return programs;
}

String _unescaped(String text) => text.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);

String unmunged(String key, String Function(List<int> bytes) decodeLocal) {
  final bytes = <int>[];
  for (var i = 0; i < key.length; i++) {
    final code = key[i] == '%' && i + 2 < key.length ? int.tryParse(key.substring(i + 1, i + 3), radix: 16) : null;
    if (code == null) {
      bytes.addAll(utf8.encode(key[i]));
    } else {
      bytes.add(code);
      i += 2;
    }
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return decodeLocal(bytes);
  }
}

(ProxyConfig?, String?) _proxy(
  String name,
  Map<String, String> settings,
  Map<String, Map<String, String>> sessions,
  List<Unusable> unusable,
) {
  final method = int.tryParse(settings['ProxyMethod'] ?? '') ?? 0;
  final host = settings['ProxyHost'] ?? '';
  final port = int.tryParse(settings['ProxyPort'] ?? '');
  final user = settings['ProxyUsername'] ?? '';
  final password = settings['ProxyPassword'] ?? '';
  const throughSsh = 6;
  final kind = switch (method) {
    2 => ProxyKind.socks5,
    3 => ProxyKind.http,
    _ => null,
  };
  if (method == 0) return (null, null);
  if (host.isEmpty || port == null || (kind == null && method != throughSsh)) {
    unusable.add((name: name, issue: ImportIssue.proxyKind));
    return (null, null);
  }
  if (kind == null) {
    final hop = sessions.containsKey(host) ? host : '${user.isEmpty ? '' : '$user@'}$host:$port';
    return (null, hop);
  }
  return (
    ProxyConfig(
      kind: kind,
      host: host,
      port: port,
      username: user.isEmpty ? null : user,
      password: password.isEmpty ? null : password,
    ),
    null,
  );
}

List<ImportedForward> _tunnels(String name, String text, List<Unusable> unusable) {
  final forwards = <ImportedForward>[];
  for (final tunnel in text.split(',').where((t) => t.trim().isNotEmpty)) {
    final match = RegExp(r'^[46]?([LRD])([^=]*)(?:=(.*))?$').firstMatch(tunnel.trim());
    final destination = match?[3] ?? '';
    final kind = match?[1] == 'D' || destination == 'D'
        ? ForwardKind.dynamic
        : match?[1] == 'R'
        ? ForwardKind.remote
        : ForwardKind.local;
    final forward = match == null ? null : parseTunnel(kind, match[2]!, destination);
    if (forward == null) {
      unusable.add((name: '$name: $tunnel', issue: ImportIssue.tunnel));
    } else {
      forwards.add(forward);
    }
  }
  return forwards;
}
