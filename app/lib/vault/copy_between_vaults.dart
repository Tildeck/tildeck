import 'host_settings.dart';
import 'models.dart';
import 'take_back.dart';
import 'vault.dart';

enum SecretKind { password, telnetPassword, privateKey }

typedef EntrySecret = ({String entryId, SecretKind kind});

typedef LeftOut = ({VaultEntry entry, List<HostEntry> usedBy});

class CopyPlan {
  CopyPlan.of(this.from, Iterable<VaultEntry> chosen) : _chosenIds = {for (final entry in chosen) entry.id} {
    if (from.takesChanges) latestOf(from, chosen).forEach(_take);
  }

  final Vault from;
  final Set<String> _chosenIds;
  final _taken = <String, VaultEntry>{};
  final _leftOut = <String, LeftOut>{};

  final withoutTheirRoute = <HostEntry>[];

  Iterable<LeftOut> get leftOut => _leftOut.values;

  List<VaultEntry> get chosen => [
    for (final entry in _taken.values)
      if (_chosenIds.contains(entry.id)) entry,
  ];

  List<EntrySecret> get secrets => [for (final entry in _taken.values) ..._secretsOf(entry)];

  VaultEntry entryOf(EntrySecret secret) => _taken[secret.entryId]!;

  List<VaultEntry> comingAlong(Set<EntrySecret> ticked) => [
    for (final entry in _copied(ticked))
      if (!_chosenIds.contains(entry.id)) entry,
  ];

  bool copiesSomething(Set<EntrySecret> ticked) => _copied(ticked).isNotEmpty;

  List<VaultEntry> copiesFor(Vault target, Set<EntrySecret> ticked) {
    final copied = _copied(ticked).toList();
    final ids = {for (final entry in copied) entry.id: target.newId()};
    final folders = {
      for (final snippet in copied.whereType<SnippetEntry>())
        if (snippet.folder.isNotEmpty) snippet.folder,
    }.difference({for (final folder in target.snippetFolders) folder.name});
    return [
      for (final name in folders) SnippetFolderEntry(id: target.newId(), name: name),
      for (final entry in copied)
        VaultEntry.fromJson(ids[entry.id]!, entry.type, {
          ...entry.dataJson(),
          if (entry is HostEntry && target is! SharedVault) 'own_sign_in': null,
          ..._changesOf(entry, ids, (kind, value) => ticked.contains((entryId: entry.id, kind: kind)) ? value : null),
        }),
    ];
  }

  Iterable<VaultEntry> _copied(Set<EntrySecret> ticked) => _taken.values.where(
    (entry) => entry is! KeyEntry || ticked.contains((entryId: entry.id, kind: SecretKind.privateKey)),
  );

  void _take(VaultEntry? entry) {
    if (entry == null || _taken.containsKey(entry.id)) return;
    if (!SharedVault.canHold(entry)) return _leaveOut(entry);
    if (entry is! HostEntry) {
      _taken[entry.id] = entry;
      return _referencesOf(entry).forEach(_takeById);
    }
    final host = _withoutGroup(from, entry);
    _taken[host.id] = host;
    _referencesOf(host).forEach(_takeById);
    final proxy = from.entry<VaultEntry>(host.proxyId);
    if (proxy is RelayEntry) _leaveOut(proxy, usedBy: host);
    if (from.entry<CloudLinkEntry>(entry.cloud?.linkId) case final link?) _leaveOut(link, usedBy: host);
    final routeIsBroken =
        host.jumpHostIds.any((id) => from.entry<HostEntry>(id) == null) ||
        host.proxyId != null && proxy is! ProxyEntry && proxy is! RelayEntry;
    if (routeIsBroken) withoutTheirRoute.add(host);
  }

  void _takeById(String? id) => _take(from.entry<VaultEntry>(id));

  void _leaveOut(VaultEntry entry, {HostEntry? usedBy}) {
    final known = _leftOut.putIfAbsent(entry.id, () => (entry: entry, usedBy: []));
    if (usedBy != null) known.usedBy.add(usedBy);
  }
}

List<String?> _referencesOf(VaultEntry entry) => switch (entry) {
  HostEntry() => [...entry.jumpHostIds, entry.proxyId, entry.identityId, entry.keyId, entry.startupSnippetId],
  IdentityEntry(:final keyId) => [keyId],
  PortForwardEntry(:final hostId) => [hostId],
  _ => const [],
};

List<EntrySecret> _secretsOf(VaultEntry entry) => [
  for (final (kind, value) in switch (entry) {
    HostEntry(:final password, :final telnet) => [
      (SecretKind.password, password),
      (SecretKind.telnetPassword, telnet?.password),
    ],
    IdentityEntry(:final password) || ProxyEntry(:final password) => [(SecretKind.password, password)],
    KeyEntry(:final privateKey) => [(SecretKind.privateKey, privateKey)],
    _ => const <(SecretKind, String?)>[],
  })
    if (value != null && value.isNotEmpty) (entryId: entry.id, kind: kind),
];

Map<String, Object?> _changesOf(
  VaultEntry entry,
  Map<String, String> ids,
  String? Function(SecretKind kind, String? value) ifTicked,
) {
  switch (entry) {
    case HostEntry(:final password, :final telnet):
      final jumps = [for (final id in entry.jumpHostIds) ?ids[id]], keyId = ids[entry.keyId];
      return {
        ..._through(jumps),
        'proxy_id': ids[entry.proxyId],
        'identity_id': ids[entry.identityId],
        'startup_snippet_id': ids[entry.startupSnippetId],
        'key_id': keyId,
        'auth': (keyId == null ? HostAuth.password : HostAuth.key).name,
        'password': ifTicked(SecretKind.password, password),
        if (telnet != null)
          'telnet': {...telnet.toJson(), 'password': ifTicked(SecretKind.telnetPassword, telnet.password)},
        'cloud': null,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
    case IdentityEntry(:final password, :final keyId):
      return {'password': ifTicked(SecretKind.password, password), 'key_id': ids[keyId]};
    case ProxyEntry(:final password):
      return {'password': ifTicked(SecretKind.password, password)};
    case SnippetEntry(:final targets):
      return {
        'targets': [for (final id in targets) ?ids[id]],
      };
    case PortForwardEntry(:final hostId):
      return {'host_id': ids[hostId] ?? '', 'auto_start': false};
    default:
      return const {};
  }
}

HostEntry _withoutGroup(Vault vault, HostEntry host) {
  final group = GroupSettings.of(vault, host.group);
  return VaultEntry.fromJson(host.id, host.type, {
        ...host.dataJson(),
        'group': '',
        'cloud': null,
        'env': {...group.env, ...host.env},
        'terminal_type': host.terminalType ?? group.terminalType?.value,
        'own_charset': (host.charset ?? group.charset?.value)?.name,
        'own_backspace_is_ctrl_h': host.backspaceIsCtrlH ?? group.backspaceIsCtrlH?.value,
        'terminal_theme': host.terminalTheme ?? group.terminalTheme?.value,
        'terminal_font': host.terminalFont ?? group.terminalFont?.value,
        'terminal_font_size': host.terminalFontSize ?? group.terminalFontSize?.value,
        if (!host.isSerial) ..._connectionOf(vault, host, group),
      })
      as HostEntry;
}

Map<String, Object?> _connectionOf(Vault vault, HostEntry host, GroupSettings group) {
  final jumps = JumpRoute.idsOf(vault, host);
  final proxyId = jumps.isNotEmpty || host.noProxy ? null : host.proxyId ?? group.proxyId?.value;
  return {
    ..._signInOf(vault, host),
    'own_sign_in': signsInAsTheUser(vault, host) ? true : null,
    ..._portOf(vault, host),
    if (host.telnet case final telnet?)
      'telnet': {...telnet.toJson(), ..._signInOf(vault, host.overTelnet), ..._portOf(vault, host.overTelnet)},
    ..._through(jumps),
    'proxy_id': proxyId,
    'startup_snippet_id': startupSnippetIdOf(vault, host),
    'own_agent_forwarding': host.agentForwarding ?? group.agentForwarding?.value,
    'own_allow_old_algorithms': host.allowOldAlgorithms ?? group.allowOldAlgorithms?.value,
    'own_mosh': host.mosh ?? (group.mosh == null ? null : SessionSettings.of(vault, host).mosh),
    'mosh_command': host.moshCommand ?? group.moshCommand?.value,
  };
}

Map<String, Object?> _signInOf(Vault vault, HostEntry host) {
  final signIn = SignIn.of(vault, host), identity = identityUsedBy(vault, host);
  final asIdentity = identity != null && identity.username == signIn.username;
  return {
    'username': asIdentity ? host.username : signIn.username,
    'identity_id': asIdentity ? identity.id : null,
    'password': asIdentity ? null : signIn.password,
    'key_id': asIdentity ? null : signIn.keyId,
  };
}

Map<String, Object?> _portOf(Vault vault, HostEntry host) {
  final port = portOf(vault, host);
  return {'port': port, 'own_port': host.ownPort || port != host.port};
}

Map<String, Object?> _through(List<String> jumps) => {
  'jump_host_id': jumps.lastOrNull,
  'earlier_jump_host_ids': [...jumps.take(jumps.isEmpty ? 0 : jumps.length - 1)],
};
