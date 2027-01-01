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
  final identities = <String>[];
  final snippets = <String>[];
  final forwards = <String>[];
  final proxies = <String>[];
  final agentForwardingLeftOff = <String>[];
  var trustedServers = 0;
  final alreadySaved = <String>[];
  final unusable = <Unusable>[];

  bool get addedNothing =>
      hosts.isEmpty &&
      jumpHosts.isEmpty &&
      keys.isEmpty &&
      identities.isEmpty &&
      snippets.isEmpty &&
      forwards.isEmpty &&
      trustedServers == 0;
}

HostEntry? savedHostLike(Vault vault, ImportedHost host, {required String username}) =>
    _savedHostsLike(vault, host, username).firstOrNull;

Iterable<HostEntry> _savedHostsLike(Vault vault, ImportedHost host, String username) {
  final imported = withAddressInTheVault(
    vault,
    HostEntry(
      id: '',
      name: host.alias,
      host: host.address,
      port: host.portOrUsual,
      ownPort: host.port != null,
      username: username,
      group: host.group,
      protocol: host.telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh,
    ),
  );
  return vault.hosts.where((saved) {
    if (saved.protocol != imported.protocol || saved.host.toLowerCase() != imported.host.toLowerCase()) return false;
    final h = withAddressInTheVault(vault, saved);
    return h.port == imported.port && (imported.username.isEmpty || h.username == imported.username);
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

List<ImportedKey> looseKeys(Vault vault, ImportFound found) => [
  ...{...found.keys, for (final host in _savedAlready(vault, found)) ?host.key},
];

List<ImportedIdentity> looseIdentities(Vault vault, ImportFound found) => [
  ...{...found.identities, for (final host in _savedAlready(vault, found)) ?host.identity},
];

Iterable<ImportedHost> _savedAlready(Vault vault, ImportFound found) =>
    found.hosts.where((host) => savedHostLike(vault, host, username: found.userOf(host)) != null);

List<ImportedSnippet> newSnippets(Vault vault, ImportFound found) => [
  for (final snippet in found.snippets)
    if (!vault.snippets.any((saved) => _isSame(saved, snippet))) snippet,
];

bool _isSame(SnippetEntry saved, ImportedSnippet snippet) =>
    saved.name == snippet.name && saved.command == snippet.command && saved.folder == snippet.folder;

typedef UnlockKey = Future<KeyUnlock?> Function(String name, String privateKey);

Future<KeyUnlock?> _noPassphrase(String name, String privateKey) async => null;

Future<ImportResult> importFound(
  Vault vault,
  ImportFound found, {
  required Set<String> hosts,
  required Set<String> keys,
  Set<String> identities = const {},
  bool snippets = false,
  bool serverKeys = true,
  bool passwords = false,
  required Future<String?> Function(String path) readKeyFile,
  UnlockKey unlockKey = _noPassphrase,
}) async {
  final passphrases = KeyPassphrases.of(vault);
  final import = _Import(
    vault,
    found,
    snippets: snippets,
    passwords: passwords,
    readKeyFile: readKeyFile,
    unlockKey: unlockKey,
  );
  for (final key in looseKeys(vault, found)) {
    if (keys.contains(key.name)) await import.addKey(key);
  }
  for (final identity in looseIdentities(vault, found)) {
    if (identities.contains(identity.name)) await import.addIdentity(identity);
  }
  if (snippets) newSnippets(vault, found).forEach(import.snippetId);
  final chosen = [
    for (final host in found.hosts)
      if (hosts.contains(host.alias) && savedHostLike(vault, host, username: found.userOf(host)) == null) host,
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
    required this.snippets,
    required this.passwords,
    required this.readKeyFile,
    required this.unlockKey,
  });

  final Vault vault;
  final ImportFound found;
  final bool snippets;
  final bool passwords;
  final Future<String?> Function(String path) readKeyFile;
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

  Future<String?> addKey(ImportedKey key) async =>
      _keyIds.containsKey(key.text) ? _keyIds[key.text] : _keyIds[key.text] = await _newKey(key);

  Future<String?> _newKey(ImportedKey key) async {
    final ImportedKey(:name, text: file, :passphrase) = key;
    KeyUnlock? unlock;
    if (_needsPassphrase(file)) {
      unlock = passwords && passphrase != null ? (passphrase: passphrase, save: true) : await unlockKey(name, file);
    }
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
    if (unlock != null && !unlock.save) passphrasesNotSaved[entry.privateKey!] = unlock.passphrase;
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
    return text == null ? null : addKey(ImportedKey(path.split(RegExp(r'[\\/]')).last, text));
  }

  Future<void> addIdentity(ImportedIdentity identity) async {
    final saved = await _savedIdentities(identity);
    if (saved.isEmpty || (passwords && identity.password != null)) await identityId(identity);
  }

  Future<Iterable<IdentityEntry>> _savedIdentities(ImportedIdentity identity) async {
    final keyId = identity.key == null ? null : await addKey(identity.key!);
    return _all(
      vault.identities,
    ).where((saved) => saved.name == identity.name && saved.username == identity.username && saved.keyId == keyId);
  }

  Future<String> identityId(ImportedIdentity identity) async {
    final ImportedIdentity(:name, :username, :key) = identity;
    final keyId = key == null ? null : await addKey(key);
    final password = passwords ? identity.password : null;
    final existing = (await _savedIdentities(identity)).where((saved) => saved.password == password).firstOrNull;
    if (existing != null) return existing.id;
    final entry = IdentityEntry(id: vault.newId(), name: name, username: username, password: password, keyId: keyId);
    entries.add(entry);
    result.identities.add(name);
    return entry.id;
  }

  String? snippetId(ImportedSnippet snippet) {
    final existing = _all(vault.snippets).where((saved) => _isSame(saved, snippet)).firstOrNull;
    if (existing != null) return existing.id;
    if (!snippets) return null;
    final ImportedSnippet(:name, :command, :folder) = snippet;
    final entry = SnippetEntry(id: vault.newId(), name: name, command: command, folder: folder);
    entries.add(entry);
    result.snippets.add(name);
    return entry.id;
  }

  Future<String?> _firstKeyOf(ImportedHost host) async {
    if (host.signInKey case final key?) return addKey(key);
    for (final path in host.identityFiles) {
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
      if (!added && savedHostLike(vault, host, username: found.userOf(host)) != null) {
        result.alreadySaved.add(host.alias);
      }
    }
  }

  Future<void> _addHost(ImportedHost host, {required String id, required String name}) async {
    final identity = host.identity == null ? null : await identityId(host.identity!);
    var keyId = host.key == null ? null : await addKey(host.key!);
    for (final path in host.identityFiles) {
      final id = await _keyIn(path);
      keyId ??= id;
    }
    final jumps = [for (final hop in host.jumps) await _jumpHost(hop, keyFile: host.jumpKeyFile)];
    final wouldForwardAgent =
        host.agentForwarding ?? GroupSettings.of(vault, host.group).agentForwarding?.value ?? false;
    if (wouldForwardAgent && !host.telnet) result.agentForwardingLeftOff.add(name);
    entries.add(
      HostEntry(
        id: id,
        name: name,
        host: host.address,
        port: host.portOrUsual,
        ownPort: host.port != null,
        username: identity == null ? found.userOf(host) : '',
        identityId: identity,
        auth: keyId == null ? HostAuth.password : HostAuth.key,
        password: passwords ? host.password : null,
        keyId: keyId,
        jumpHostId: jumps.lastOrNull,
        earlierJumpHostIds: jumps.isEmpty ? const [] : jumps.sublist(0, jumps.length - 1),
        proxyId: _proxyId(host.proxy),
        group: host.group,
        tags: host.tags,
        protocol: host.telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh,
        agentForwarding: wouldForwardAgent ? false : host.agentForwarding,
        startupSnippetId: host.startupSnippet == null ? null : snippetId(host.startupSnippet!),
        env: host.env,
        mosh: host.mosh,
        backspaceIsCtrlH: host.backspaceIsCtrlH,
        os: host.os,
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
    final sameAsKnown =
        known != null &&
        !known.telnet &&
        (port == null || port == known.portOrUsual) &&
        (user == null || user == found.userOf(known));
    final jump = sameAsKnown && keyFile == null
        ? known
        : ImportedHost(
            alias: name,
            hostName: known?.address ?? name,
            user: user ?? known?.user,
            port: port ?? known?.port,
            password: known?.password,
            identityFiles: keyFile == null ? known?.identityFiles ?? const [] : [keyFile],
            usesDefaultKey: keyFile == null && (known?.usesDefaultKey ?? false),
            jumps: known?.jumps ?? const [],
            jumpKeyFile: known?.jumpKeyFile,
            proxy: known?.proxy,
            group: known?.group ?? '',
            agentForwarding: known?.agentForwarding,
          );
    final chosenId = sameAsKnown ? _hostIds[name] : null;
    if (chosenId != null && keyFile == null) return chosenId;
    final savedLike = [
      ..._savedHostsLike(vault, jump, found.userOf(jump)),
      if (known == null)
        ...vault.hosts
            .where((h) => h.isSsh && h.name == name)
            .map((h) => withAddressInTheVault(vault, h))
            .where((h) => (user == null || h.username == user) && (port == null || h.port == port)),
    ];
    if (savedLike.length == 1 && !jump.namesItsKey) return savedLike.single.id;
    final keyId = await _firstKeyOf(jump);
    if (chosenId != null && await _firstKeyOf(known!) == keyId) return chosenId;
    final saved =
        savedLike.where((h) => keyId == null || SignIn.of(vault, h).keyId == keyId).firstOrNull ??
        (jump.namesItsKey ? null : savedLike.firstOrNull);
    if (saved != null) return saved.id;
    final connection = identical(jump, known) ? jump : (jump.connection, keyId ?? jump.keyFiles);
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
