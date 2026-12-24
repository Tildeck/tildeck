import '../ssh/known_hosts_file.dart';
import '../ssh/proxy.dart';
import 'models.dart';

typedef ImportedForward = ({ForwardKind kind, String bindHost, int bindPort, String destHost, int destPort});

class ImportedHost {
  ImportedHost({
    required this.alias,
    this.hostName,
    this.user,
    this.port,
    this.password,
    this.identityFiles = const [],
    this.jumps = const [],
    this.proxy,
    this.forwards = const [],
    this.group = '',
    this.tags = const [],
    this.telnet = false,
  });

  final String alias;
  final String? hostName;
  final String? user;
  final int? port;
  final String? password;
  final List<String> identityFiles;
  final List<String> jumps;
  final ProxyConfig? proxy;
  final List<ImportedForward> forwards;
  final String group;
  final List<String> tags;
  final bool telnet;

  String get address => hostName ?? alias;
  int get portOrUsual => port ?? (telnet ? 23 : 22);
}

class ImportedKey {
  const ImportedKey(this.name, this.text);

  final String name;
  final String text;
}

enum ImportIssue {
  keyFileMissing,
  keyUnreadable,
  sessionKind,
  proxyKind,
  tunnel,
  includeMissing,
  hiddenServerNames,
  otherKeyTrusted,
  ansibleVault,
  ansibleTemplate,
  ansibleConnection,
  ansibleRange,
}

typedef Unusable = ({String name, ImportIssue issue});

class ImportFound {
  const ImportFound({
    this.hosts = const [],
    this.keys = const [],
    this.knownHosts,
    this.unusable = const [],
    this.passwordProtected = false,
  });

  final List<ImportedHost> hosts;
  final List<ImportedKey> keys;
  final KnownHostsFile? knownHosts;
  final List<Unusable> unusable;
  final bool passwordProtected;

  bool get hasPasswords => hosts.any((h) => h.password != null || h.proxy?.password != null);
}

class UniqueNames {
  final _taken = <String>{};

  String of(String name) {
    var unique = name;
    for (var n = 2; !_taken.add(unique); n++) {
      unique = '$name ($n)';
    }
    return unique;
  }
}

ImportedForward? parseTunnel(ForwardKind kind, String listen, String destination) {
  final (bindHost, bindPort) = _hostAndPort(listen);
  if (bindPort == null) return null;
  if (kind == ForwardKind.dynamic) {
    return (kind: kind, bindHost: bindHost ?? '127.0.0.1', bindPort: bindPort, destHost: '', destPort: 0);
  }
  final (destHost, destPort) = _hostAndPort(destination);
  if (destHost == null || destPort == null) return null;
  return (kind: kind, bindHost: bindHost ?? '127.0.0.1', bindPort: bindPort, destHost: destHost, destPort: destPort);
}

(String?, int?) _hostAndPort(String text) {
  final match = RegExp(r'^(?:\[([^\]]+)\]:|(.+):)?(\d+)$').firstMatch(text.trim());
  final port = int.tryParse(match?[3] ?? '');
  return (match?[1] ?? match?[2], port == null || port < 1 || port > 65535 ? null : port);
}
