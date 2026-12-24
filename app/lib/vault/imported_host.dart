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
    this.jumpKeyFile,
    this.proxy,
    this.forwards = const [],
    this.group = '',
    this.tags = const [],
    this.telnet = false,
    this.agentForwarding = false,
  });

  final String alias;
  final String? hostName;
  final String? user;
  final int? port;
  final String? password;
  final List<String> identityFiles;
  final List<String> jumps;
  final String? jumpKeyFile;
  final ProxyConfig? proxy;
  final List<ImportedForward> forwards;
  final String group;
  final List<String> tags;
  final bool telnet;
  final bool agentForwarding;

  String get address => hostName ?? alias;
  int get portOrUsual => port ?? (telnet ? 23 : 22);

  static final _hopHost = RegExp(r'^(ssh://)?(.+@)?([^@:]+)(:\d+)?$');

  ImportedHost renamed(Map<String, String> names) => ImportedHost(
    alias: names[alias] ?? alias,
    hostName: address,
    user: user,
    port: port,
    password: password,
    identityFiles: identityFiles,
    jumps: [
      for (final hop in jumps)
        names[hop] ??
            hop.replaceFirstMapped(_hopHost, (m) => '${m[1] ?? ''}${m[2] ?? ''}${names[m[3]] ?? m[3]}${m[4] ?? ''}'),
    ],
    jumpKeyFile: jumpKeyFile,
    proxy: proxy,
    forwards: forwards,
    group: group,
    tags: tags,
    telnet: telnet,
    agentForwarding: agentForwarding,
  );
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
  passwordLeftOut,
  passwordProtected,
  nothingFound,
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

  static ImportFound all(List<ImportFound> files) {
    final hosts = <ImportedHost>[];
    final hostNames = UniqueNames(), keyNames = UniqueNames();
    final taken = <Object, String>{};
    for (final file in files) {
      final names = <String, String>{};
      final fresh = <ImportedHost>[];
      for (final host in file.hosts) {
        names[host.alias] = taken.putIfAbsent((host.alias, host.address, host.portOrUsual, host.user), () {
          fresh.add(host);
          return hostNames.of(host.alias);
        });
      }
      hosts.addAll([for (final host in fresh) host.renamed(names)]);
    }
    return ImportFound(
      hosts: hosts,
      keys: [
        for (final file in files)
          for (final key in file.keys) ImportedKey(keyNames.of(key.name), key.text),
      ],
      knownHosts: KnownHostsFile.all([for (final file in files) ?file.knownHosts]),
      unusable: [for (final file in files) ...file.unusable],
    );
  }

  ImportFound orLeftOut(String fileName) => passwordProtected
      ? ImportFound(unusable: [(name: fileName, issue: ImportIssue.passwordProtected)])
      : hosts.isEmpty && keys.isEmpty && knownHosts == null && unusable.isEmpty
      ? ImportFound(unusable: [(name: fileName, issue: ImportIssue.nothingFound)])
      : this;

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
