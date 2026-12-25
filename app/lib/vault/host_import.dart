import '../ssh/known_hosts_file.dart';
import '../ssh/private_keys.dart';
import '../ssh/proxy.dart';
import '../ssh/ssh_connector.dart' show ConnectionProtocol;
import 'host_settings.dart';
import 'imported_host.dart';
import 'key_passphrases.dart';
import 'models.dart';
import 'new_key.dart';
import 'vault.dart';

class ImportResult {
  final hosts = <String>[];
  final jumpHosts = <String>[];
  final keys = <String>[];
  final forwards = <String>[];
  final proxies = <String>[];
  var trustedServers = 0;
  final alreadySaved = <String>[];
  final unusable = <Unusable>[];

  bool get addedNothing =>
      hosts.isEmpty && jumpHosts.isEmpty && keys.isEmpty && forwards.isEmpty && trustedServers == 0;
}

String _userOf(ImportedHost host, String defaultUser) => host.user ?? (host.telnet ? '' : defaultUser);

HostEntry? savedHostLike(Vault vault, ImportedHost host, String defaultUser) =>
    _savedHostsLike(vault, host, defaultUser).firstOrNull;

Iterable<HostEntry> _savedHostsLike(Vault vault, ImportedHost host, String defaultUser) {
  final imported = withInheritedAddress(
    vault,
    HostEntry(
      id: '',
      name: host.alias,
      host: host.address,
      port: host.portOrUsual,
      ownPort: host.port != null,
      username: _userOf(host, defaultUser),
      group: host.group,
      protocol: host.telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh,
    ),
  );
  return vault.hosts.where((saved) {
    if (saved.protocol != imported.protocol || saved.host.toLowerCase() != imported.host.toLowerCase()) return false;
    final h = withInheritedAddress(vault, saved);
    return h.port == imported.port && h.username == imported.username;
  });
}

List<ServerKey> newServerKeys(Vault vault, ImportFound found) {
  final file = found.knownHosts;
  if (file == null) return const [];
  final trusted = _trusted(vault);
  return [
    for (final key in file.keysFor(_servers(vault, found)))
      if (!trusted.containsKey(key.server)) key,
  ];
}

Map<ServerAddress, String> _trusted(Vault vault) => {
  for (final k in vault.knownHosts) (host: k.host.toLowerCase(), port: k.port): k.fingerprint,
};

Iterable<ServerAddress> _servers(Vault vault, ImportFound found) => {
  for (final h in found.hosts) (host: h.address, port: h.portOrUsual),
  for (final h in vault.hosts) (host: h.host, port: portOf(vault, h)),
};

typedef UnlockKey = Future<KeyUnlock?> Function(String name, String privateKey);

Future<KeyUnlock?> _noPassphrase(String name, String privateKey) async => null;

Future<ImportResult> importFound(
  Vault vault,
  ImportFound found, {
  required Set<String> hosts,
  required Set<String> keys,
  bool serverKeys = true,
  bool passwords = false,
  required Future<String?> Function(String path) readKeyFile,
  required String defaultUser,
  UnlockKey unlockKey = _noPassphrase,
}) async {
  final passphrases = KeyPassphrases.of(vault);
  final import = _Import(
    vault,
    found,
    passwords: passwords,
    readKeyFile: readKeyFile,
    defaultUser: defaultUser,
    unlockKey: unlockKey,
  );
  for (final key in found.keys) {
    if (keys.contains(key.name)) await import.addKey(key.name, key.text);
  }
  final chosen = [
    for (final host in found.hosts)
      if (hosts.contains(host.alias)) host,
  ];
  await import.addHosts(chosen);
  if (serverKeys) import.addServerKeys();
  import.result.unusable.addAll(found.unusable);
  await vault.addAllOrNone(import.entries);
  import.passphrasesNotSaved.forEach(passphrases.remember);
  return import.result;
}

class _Import {
  _Import(
    this.vault,
    this.found, {
    required this.passwords,
    required this.readKeyFile,
    required this.defaultUser,
    required this.unlockKey,
  });

  final Vault vault;
  final ImportFound found;
  final bool passwords;
  final Future<String?> Function(String path) readKeyFile;
  final String defaultUser;
  final UnlockKey unlockKey;

  final passphrasesNotSaved = <String, String>{};
  final entries = <VaultEntry>[];
  final result = ImportResult();
  final _added = DateTime.now();
  final _keyFiles = <String, String?>{};
  final _keyIds = <String, String?>{};
  final _hostIds = <String, String>{};
  final _jumpHostIds = <Object, String>{};
  final _jumpHostNames = UniqueNames();

  late final _byAlias = {for (final host in found.hosts) host.alias: host};

  Iterable<T> _all<T extends VaultEntry>(Iterable<T> saved) => saved.followedBy(entries.whereType<T>());

  Future<String?> addKey(String name, String file) async =>
      _keyIds.containsKey(file) ? _keyIds[file] : _keyIds[file] = await _newKey(name, file);

  Future<String?> _newKey(String name, String file) async {
    KeyUnlock? unlock;
    if (_needsPassphrase(file)) unlock = await unlockKey(name, file);
    final KeyEntry entry;
    try {
      entry = await newKeyEntry(
        vault,
        name: name,
        pem: file,
        passphrase: unlock?.passphrase ?? '',
        savePassphrase: unlock?.save ?? true,
      );
    } on PrivateKeyException {
      result.unusable.add((name: name, issue: ImportIssue.keyUnreadable));
      return null;
    }
    final same = _all(vault.keys).where((k) => k.fingerprint == entry.fingerprint).firstOrNull;
    if (same != null) return same.id;
    if (unlock != null && !unlock.save) passphrasesNotSaved[entry.id] = unlock.passphrase;
    entries.add(entry);
    result.keys.add(name);
    return entry.id;
  }

  static bool _needsPassphrase(String file) {
    try {
      openPrivateKey(file);
    } on PrivateKeyException catch (e) {
      return e.problem == PrivateKeyProblem.passphraseNeeded;
    }
    return false;
  }

  Future<String?> _keyIn(String path) async {
    if (!_keyFiles.containsKey(path)) {
      _keyFiles[path] = await readKeyFile(path);
      if (_keyFiles[path] == null) result.unusable.add((name: path, issue: ImportIssue.keyFileMissing));
    }
    final text = _keyFiles[path];
    return text == null ? null : addKey(path.split(RegExp(r'[\\/]')).last, text);
  }

  Future<String?> _firstKeyIn(List<String> paths) async {
    for (final path in paths) {
      if (await _keyIn(path) case final id?) return id;
    }
    return null;
  }

  Future<void> addHosts(List<ImportedHost> chosen) async {
    for (final host in chosen) {
      _hostIds[host.alias] = vault.newId();
    }
    for (final host in chosen) {
      await _addHost(host, id: _hostIds[host.alias]!, name: host.alias);
      result.hosts.add(host.alias);
    }
    for (final host in found.hosts) {
      final added = _hostIds.containsKey(host.alias) || result.jumpHosts.contains(host.alias);
      if (!added && savedHostLike(vault, host, defaultUser) != null) {
        result.alreadySaved.add(host.alias);
      }
    }
  }

  Future<void> _addHost(ImportedHost host, {required String id, required String name}) async {
    String? keyId;
    for (final path in host.identityFiles) {
      final id = await _keyIn(path);
      keyId ??= id;
    }
    final jumps = [for (final hop in host.jumps) await _jumpHost(hop, keyFile: host.jumpKeyFile)];
    entries.add(
      HostEntry(
        id: id,
        name: name,
        host: host.address,
        port: host.portOrUsual,
        ownPort: host.port != null,
        username: _userOf(host, defaultUser),
        auth: keyId == null ? HostAuth.password : HostAuth.key,
        password: passwords ? host.password : null,
        keyId: keyId,
        jumpHostId: jumps.lastOrNull,
        earlierJumpHostIds: jumps.isEmpty ? const [] : jumps.sublist(0, jumps.length - 1),
        proxyId: _proxyId(host.proxy),
        group: host.group,
        tags: host.tags,
        protocol: host.telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh,
        agentForwarding: host.agentForwarding,
        createdAt: _added,
      ),
    );
    for (final forward in host.forwards) {
      final rule = '${host.alias}: ${forward.bindPort}';
      entries.add(
        PortForwardEntry(
          id: vault.newId(),
          name: rule,
          hostId: id,
          kind: forward.kind,
          bindHost: forward.bindHost,
          bindPort: forward.bindPort,
          destHost: forward.destHost,
          destPort: forward.destPort,
        ),
      );
      result.forwards.add(rule);
    }
  }

  static final _hop = RegExp(r'^(?:(.+)@)?(?:\[([^\]]+)\]|([^:]+)|(.+?))(?::(\d+))?$');

  Future<String> _jumpHost(String hop, {String? keyFile}) async {
    final written = _byAlias.containsKey(hop) ? null : _hop.firstMatch(hop.replaceFirst('ssh://', ''));
    final user = written?[1];
    final name = written?[2] ?? written?[3] ?? written?[4] ?? hop;
    final port = int.tryParse(written?[5] ?? '');
    final known = _byAlias[name];
    final jump = ImportedHost(
      alias: name,
      hostName: known?.address ?? name,
      user: user ?? known?.user ?? defaultUser,
      port: port ?? known?.port,
      password: known?.password,
      identityFiles: keyFile == null ? known?.identityFiles ?? const [] : [keyFile],
      usesDefaultKey: keyFile == null && (known?.usesDefaultKey ?? false),
      jumps: known?.jumps ?? const [],
      jumpKeyFile: known?.jumpKeyFile,
      proxy: known?.proxy,
      group: known?.group ?? '',
    );
    final sameAsKnown =
        known != null && known.portOrUsual == jump.portOrUsual && _userOf(known, defaultUser) == jump.user;
    final chosenId = sameAsKnown ? _hostIds[name] : null;
    if (chosenId != null && keyFile == null) return chosenId;
    final savedLike = [
      ..._savedHostsLike(vault, jump, defaultUser),
      if (known == null)
        ...vault.hosts
            .where((h) => h.isSsh && h.name == name)
            .map((h) => withInheritedAddress(vault, h))
            .where((h) => (user == null || h.username == user) && (port == null || h.port == port)),
    ];
    if (savedLike.length == 1 && !jump.namesItsKey) return savedLike.single.id;
    final keyId = await _firstKeyIn(jump.identityFiles);
    if (chosenId != null && await _firstKeyIn(known!.identityFiles) == keyId) return chosenId;
    final saved =
        savedLike.where((h) => keyId == null || SignIn.of(vault, h).keyId == keyId).firstOrNull ??
        (jump.namesItsKey ? null : savedLike.firstOrNull);
    if (saved != null) return saved.id;
    final connection = (jump.connection, keyId ?? jump.keyFiles);
    if (_jumpHostIds[connection] case final id?) return id;
    final id = _jumpHostIds[connection] = vault.newId();
    final alias = _jumpHostNames.of(sameAsKnown && keyFile == null ? name : hop);
    await _addHost(jump, id: id, name: alias);
    result.jumpHosts.add(alias);
    return id;
  }

  String? _proxyId(ProxyConfig? proxy) {
    if (proxy == null) return null;
    bool same(ProxyEntry p) =>
        p.kind == proxy.kind && p.host == proxy.host && p.port == proxy.port && p.username == proxy.username;
    final existing = _all(vault.proxies).where(same).firstOrNull;
    if (existing != null) return existing.id;
    final entry = ProxyEntry(
      id: vault.newId(),
      name: '${proxy.host}:${proxy.port}',
      kind: proxy.kind,
      host: proxy.host,
      port: proxy.port,
      username: proxy.username,
      password: passwords ? proxy.password : null,
    );
    entries.add(entry);
    result.proxies.add(entry.name);
    return entry.id;
  }

  void addServerKeys() {
    final file = found.knownHosts;
    if (file == null) return;
    final trusted = _trusted(vault);
    final servers = _servers(vault, found);
    for (final key in file.keysFor(servers)) {
      final known = trusted[key.server];
      final server = key.server.port == 22 ? key.server.host : '${key.server.host}:${key.server.port}';
      if (known == null) {
        entries.add(
          KnownHostEntry(
            id: vault.newId(),
            host: key.server.host,
            port: key.server.port,
            keyType: key.type,
            fingerprint: key.fingerprint,
          ),
        );
        result.trustedServers++;
      } else if (known != key.fingerprint) {
        result.unusable.add((name: server, issue: ImportIssue.otherKeyTrusted));
      }
    }
    final hidden = file.unrecognizedFor(servers);
    if (hidden > 0) result.unusable.add((name: 'known_hosts ($hidden)', issue: ImportIssue.hiddenServerNames));
  }
}
