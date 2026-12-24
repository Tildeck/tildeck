import 'dart:convert';
import 'dart:io';

import '../vault/imported_host.dart';
import '../vault/models.dart' show ForwardKind;
import 'proxy.dart';

const puttySessionsKey = r'HKCU\Software\SimonTatham\PuTTY\Sessions';

Future<List<int>?> exportPuttySessions() async {
  if (!Platform.isWindows) return null;
  final dir = await Directory.systemTemp.createTemp('tildeck-putty');
  try {
    final file = File('${dir.path}${Platform.pathSeparator}sessions.reg');
    final result = await Process.run('reg', ['export', puttySessionsKey, file.path, '/y']);
    return result.exitCode == 0 ? await file.readAsBytes() : null;
  } on IOException {
    return null;
  } finally {
    await dir.delete(recursive: true);
  }
}

bool looksLikePuttyRegistry(String text) =>
    (text.startsWith('Windows Registry Editor') || text.startsWith('REGEDIT4')) &&
    text.contains(RegExp(r'\\PuTTY\\Sessions\\', caseSensitive: false));

ImportFound parsePuttyRegistry(String text, {String Function(List<int> bytes) decodeLocal = latin1Text}) {
  final sessions = _sessions(text, decodeLocal);
  final unusable = <Unusable>[];
  final hosts = <ImportedHost>[];
  for (final MapEntry(key: name, value: settings) in sessions.entries) {
    if (name == 'Default Settings') continue;
    final protocol = settings['Protocol'] ?? 'ssh';
    final hostName = settings['HostName'] ?? '';
    if (hostName.isEmpty || (protocol != 'ssh' && protocol != 'telnet')) {
      unusable.add((name: name, issue: ImportIssue.sessionKind));
      continue;
    }
    final at = hostName.lastIndexOf('@');
    final user = settings['UserName'] ?? '';
    final (proxy, jump) = _proxy(name, settings, sessions, unusable);
    hosts.add(
      ImportedHost(
        alias: name,
        hostName: hostName.substring(at + 1),
        user: user.isNotEmpty
            ? user
            : at > 0
            ? hostName.substring(0, at)
            : null,
        port: int.tryParse(settings['PortNumber'] ?? ''),
        identityFiles: [if ((settings['PublicKeyFile'] ?? '').isNotEmpty) settings['PublicKeyFile']!],
        jumps: [?jump],
        proxy: proxy,
        forwards: protocol == 'ssh' ? _tunnels(name, settings['PortForwardings'] ?? '', unusable) : const [],
        telnet: protocol == 'telnet',
      ),
    );
  }
  return ImportFound(hosts: hosts, unusable: unusable);
}

String latin1Text(List<int> bytes) => latin1.decode(bytes);

Map<String, Map<String, String>> _sessions(String text, String Function(List<int> bytes) decodeLocal) {
  final sessions = <String, Map<String, String>>{};
  Map<String, String>? current;
  for (final line in const LineSplitter().convert(text)) {
    if (line.startsWith('[')) {
      final key = RegExp(r'\\PuTTY\\Sessions\\([^\\\]]+)\]', caseSensitive: false).firstMatch(line);
      current = key == null ? null : sessions[_sessionName(key[1]!, decodeLocal)] = {};
      continue;
    }
    final value = RegExp(r'^"((?:[^"\\]|\\.)*)"=(?:"((?:[^"\\]|\\.)*)"|dword:([0-9a-fA-F]{8}))\s*$').firstMatch(line);
    if (value == null || current == null) continue;
    current[_unescaped(value[1]!)] = value[2] != null ? _unescaped(value[2]!) : '${int.parse(value[3]!, radix: 16)}';
  }
  return sessions;
}

String _unescaped(String text) => text.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);

String _sessionName(String key, String Function(List<int> bytes) decodeLocal) {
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
