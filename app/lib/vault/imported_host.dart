import '../ssh/host_os.dart';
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
    this.usesDefaultKey = false,
    this.jumps = const [],
    this.jumpKeyFile,
    this.proxy,
    this.forwards = const [],
    this.group = '',
    this.tags = const [],
    this.telnet = false,
    this.agentForwarding,
    this.key,
    this.identity,
    this.startupSnippet,
    this.env = const {},
    this.mosh,
    this.backspaceIsCtrlH,
    this.os,
  });

  final String alias;
  final String? hostName;
  final String? user;
  final int? port;
  final String? password;
  final List<String> identityFiles;
  final bool usesDefaultKey;
  final List<String> jumps;
  final String? jumpKeyFile;
  final ProxyConfig? proxy;
  final List<ImportedForward> forwards;
  final String group;
  final List<String> tags;
  final bool telnet;
  final bool? agentForwarding;
  final ImportedKey? key;
  final ImportedIdentity? identity;
  final ImportedSnippet? startupSnippet;
  final Map<String, String> env;
  final bool? mosh;
  final bool? backspaceIsCtrlH;
  final HostOs? os;

  String get address => hostName ?? alias;
  int get portOrUsual => port ?? (telnet ? 23 : 22);
  ImportedKey? get signInKey => key ?? identity?.key;
  bool get namesItsKey => signInKey != null || (identityFiles.isNotEmpty && !usesDefaultKey);
  String get keyFiles => signInKey?.name ?? identityFiles.join('\n');

  static final _hopHost = RegExp(r'^(ssh://)?(.+@)?([^@:]+)(:\d+)?$');

  Object get connection => (
    address,
    portOrUsual,
    user,
    telnet,
    jumps.join('\n'),
    jumpKeyFile,
    proxy == null ? null : (proxy!.kind, proxy!.host, proxy!.port, proxy!.username),
  );

  ImportedHost renamed(Map<String, String> names) => ImportedHost(
    alias: names[alias] ?? alias,
    hostName: address,
    user: user,
    port: port,
    password: password,
    identityFiles: identityFiles,
    usesDefaultKey: usesDefaultKey,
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
    key: key,
    identity: identity,
    startupSnippet: startupSnippet,
    env: env,
    mosh: mosh,
    backspaceIsCtrlH: backspaceIsCtrlH,
    os: os,
  );
}

class ImportedKey {
  const ImportedKey(this.name, this.text, {this.passphrase});

  final String name;
  final String text;
  final String? passphrase;
}

class ImportedIdentity {
  const ImportedIdentity(this.name, {required this.username, this.password, this.key});

  final String name;
  final String username;
  final String? password;
  final ImportedKey? key;

  bool get hasPassword => password != null || key?.passphrase != null;
}

class ImportedSnippet {
  const ImportedSnippet(this.name, this.command, {this.folder = ''});

  final String name;
  final String command;
  final String folder;
}

enum ImportIssue {
  keyFileMissing,
  keyUnreadable,
  sessionKind,
  inPuttySession,
  proxyKind,
  passwordLeftOut,
  passwordProtected,
  nothingFound,
  tunnel,
  buttons,
  includeMissing,
  hiddenServerNames,
  otherKeyTrusted,
  ansibleVault,
  ansibleTemplate,
  ansibleConnection,
  ansibleRange,
  signInIncomplete,
  telnetBesideSsh,
  termiusUnreadable,
}

typedef Unusable = ({String name, ImportIssue issue});

class ImportFound {
  const ImportFound({
    this.hosts = const [],
    this.keys = const [],
    this.identities = const [],
    this.snippets = const [],
    this.knownHosts,
    this.unusable = const [],
    this.unlock,
    this.usualUser = '',
  });

  final List<ImportedHost> hosts;
  final List<ImportedKey> keys;
  final List<ImportedIdentity> identities;
  final List<ImportedSnippet> snippets;
  final KnownHostsFile? knownHosts;
  final List<Unusable> unusable;
  final Future<ImportFound?> Function(String password)? unlock;
  final String usualUser;

  String userOf(ImportedHost host) => host.user ?? (host.telnet ? '' : usualUser);

  static ImportFound all(List<ImportFound> files) {
    final hosts = <ImportedHost>[];
    final unusable = <Unusable>{};
    final hostNames = UniqueNames(), keyNames = UniqueNames();
    final taken = <Object, String>{};
    for (final file in files) {
      final byAlias = {for (final host in file.hosts) host.alias: host};
      final names = <String, String>{};
      final fresh = <ImportedHost>{};
      void nameAfterItsJumps(ImportedHost host) {
        if (names.containsKey(host.alias)) return;
        names[host.alias] = host.alias;
        for (final hop in host.jumps) {
          final jump = byAlias[hop] ?? byAlias[ImportedHost._hopHost.firstMatch(hop)?[3]];
          if (jump != null) nameAfterItsJumps(jump);
        }
        names[host.alias] = taken.putIfAbsent((host.alias, host.renamed(names).connection, host.keyFiles), () {
          fresh.add(host);
          return hostNames.of(host.alias);
        });
      }

      file.hosts.forEach(nameAfterItsJumps);
      hosts.addAll([
        for (final host in file.hosts)
          if (fresh.contains(host)) host.renamed(names),
      ]);
      unusable.addAll([for (final (:name, :issue) in file.unusable) (name: names[name] ?? name, issue: issue)]);
    }
    return ImportFound(
      hosts: hosts,
      keys: [
        for (final file in files)
          for (final key in file.keys) ImportedKey(keyNames.of(key.name), key.text),
      ],
      knownHosts: KnownHostsFile.all([for (final file in files) ?file.knownHosts]),
      unusable: [...unusable],
    );
  }

  ImportFound orLeftOut(String fileName) => unlock != null
      ? ImportFound(unusable: [(name: fileName, issue: ImportIssue.passwordProtected)])
      : hosts.isEmpty && keys.isEmpty && knownHosts == null && unusable.isEmpty
      ? ImportFound(unusable: [(name: fileName, issue: ImportIssue.nothingFound)])
      : this;

  bool get hasPasswords =>
      hosts.any(
        (h) =>
            h.password != null ||
            h.proxy?.password != null ||
            h.key?.passphrase != null ||
            (h.identity?.hasPassword ?? false),
      ) ||
      keys.any((k) => k.passphrase != null) ||
      identities.any((i) => i.hasPassword);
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
