import 'clouds_along.dart';
import 'folder_place.dart';
import 'groups.dart';
import 'host_folders.dart';
import 'host_settings.dart';
import 'models.dart';
import 'own_details_along.dart';
import 'take_back.dart';
import 'vault.dart';

enum SecretKind { password, telnetPassword, privateKey }

typedef EntrySecret = ({String entryId, SecretKind kind});

typedef LeftOut = ({VaultEntry entry, List<VaultEntry> usedBy});

typedef PlacedCopies = ({
  List<VaultEntry> entries,
  Map<String, String> ids,
  List<VaultEntry> reused,
  List<String> deletedIds,
  List<VaultEntry> ownDetails,
});

List<VaultEntry> entriesOn(Vault vault, String hostId) => [
  for (final forward in vault.forwards)
    if (forward.hostId == hostId) forward,
  ...vault.databasesOn(hostId),
];

class CopyPlan {
  CopyPlan.of(this.from, Iterable<VaultEntry> chosen, {this.folder})
    : links = folder == null ? const [] : cloudLinksOf(from, folder.inside(from)) {
    final entries = [...?folder?.groupsOf(from), ...latestOf(from, chosen)];
    _chosenIds = {for (final entry in entries) entry.id};
    if (!from.takesChanges) return;
    entries.forEach(_take);
    for (final host in entries.whereType<HostEntry>()) {
      entriesOn(from, host.id).forEach(_take);
    }
  }

  final Vault from;
  final FolderPlace? folder;
  final List<CloudLinkEntry> links;
  late final Set<String> _chosenIds;
  final _taken = <String, VaultEntry>{};
  final _leftOut = <String, LeftOut>{};

  final withoutTheirRoute = <HostEntry>[];

  Iterable<VaultEntry> get taken => _taken.values;

  Iterable<LeftOut> get leftOut => _leftOut.values;

  List<VaultEntry> get chosen => [
    for (final entry in _taken.values)
      if (_chosenIds.contains(entry.id)) entry,
  ];

  List<EntrySecret> get secrets => [for (final entry in _taken.values) ...secretsOf(entry).keys];

  VaultEntry entryOf(EntrySecret secret) => _taken[secret.entryId]!;

  List<VaultEntry> comingAlong(Set<EntrySecret> ticked) => [
    for (final entry in _copied(ticked))
      if (!_chosenIds.contains(entry.id)) entry,
  ];

  bool copiesSomething(Set<EntrySecret> ticked) => _copied(ticked).isNotEmpty;

  Set<String> copiedIds(Set<EntrySecret> ticked) => {for (final entry in _copied(ticked)) entry.id};

  PlacedCopies copiesInto(
    Vault target,
    Set<EntrySecret> ticked, {
    bool reusesSame = false,
    MachinesByLink listed = const {},
  }) {
    final linkedGroupIds = {for (final link in links) link.groupId};
    final mergedInto = {
      if (folder != null && folder!.merges)
        for (final entry in _taken.values.whereType<GroupEntry>())
          if (linkedGroupIds.contains(entry.id))
            entry.id: ?target.groups.where((group) => canonicalGroup(group.name) == entry.name).firstOrNull,
    };
    bool isThere(VaultEntry entry) =>
        folder != null &&
        folder!.merges &&
        entry is GroupEntry &&
        (linkedGroupIds.contains(entry.id) ? mergedInto.containsKey(entry.id) : groupNameTaken(target, entry.name));
    final copied = [
      for (final entry in _copied(ticked))
        if (!isThere(entry)) entry,
    ];
    final clouds = CloudsAlong(
      from,
      target,
      links,
      movedHostIds: {for (final host in chosen.whereType<HostEntry>()) host.id},
      listed: listed,
    );
    final ids = {for (final entry in copied) entry.id: clouds.hostIds[entry.id] ?? target.newId()};
    VaultEntry copyOf(VaultEntry entry) => VaultEntry.fromJson(ids[entry.id]!, entry.type, {
      ...entry.dataJson(),
      if (target is! SharedVault && (entry is HostEntry || entry is GroupEntry)) 'own_sign_in': null,
      ..._changesOf(entry, ids, (kind, value) => ticked.contains((entryId: entry.id, kind: kind)) ? value : null),
      if (clouds.origins[entry.id] case final origin?) 'cloud': origin.toJson(),
      if (entry is HostEntry) ...?ownDetailsAsTheHosts(from, target, entry.id),
    });
    final reused = <String, VaultEntry>{};
    if (reusesSame) {
      for (final entry in [
        ...copied.whereType<KeyEntry>(),
        ...copied.whereType<ProxyEntry>(),
        ...copied.whereType<IdentityEntry>(),
      ]) {
        final same = _sameIn(target, copyOf(entry));
        if (same == null) continue;
        ids[entry.id] = same.id;
        reused[entry.id] = same;
      }
    }
    final folders = {
      for (final snippet in copied.whereType<SnippetEntry>())
        if (snippet.folder.isNotEmpty) snippet.folder,
    }.difference({for (final folder in target.snippetFolders) folder.name});
    return (
      entries: [
        for (final name in folders) SnippetFolderEntry(id: target.newId(), name: name),
        for (final entry in copied)
          if (!reused.containsKey(entry.id)) copyOf(entry),
        ...clouds.copies(groupIdOf: (id) => mergedInto[id]?.id ?? ids[id]!),
      ],
      ids: ids,
      reused: [...reused.values, ...mergedInto.values],
      deletedIds: clouds.deletedIds,
      ownDetails: [
        if (target is SharedVault)
          for (final host in copied.whereType<HostEntry>()) ?ownDetailsIn(target, from, host.id, copyId: ids[host.id]!),
      ],
    );
  }

  static VaultEntry? _sameIn(Vault target, VaultEntry copy) =>
      <VaultEntry>[...target.keys, ...target.proxies, ...target.identities]
          .where(
            (entry) =>
                entry.type == copy.type && target.isSettled(entry) && sameData(entry.dataJson(), copy.dataJson()),
          )
          .firstOrNull;

  Iterable<VaultEntry> _copied(Set<EntrySecret> ticked) => _taken.values.where(
    (entry) => entry is! KeyEntry || ticked.contains((entryId: entry.id, kind: SecretKind.privateKey)),
  );

  void _take(VaultEntry? entry) {
    if (entry == null || _taken.containsKey(entry.id)) return;
    if (!SharedVault.canHold(entry) || entry is CloudLinkEntry || entry is CloudRefreshEntry) return _leaveOut(entry);
    if (entry is! HostEntry) {
      _taken[entry.id] = entry;
      referencesOf(entry).forEach(_takeById);
      if (entry is GroupEntry) _leaveOutRelayOf(entry, entry.proxyId);
      return;
    }
    final placed = folder?.placed(entry, flattened: () => _withoutGroup(from, entry)) ?? _withoutGroup(from, entry);
    final inherited = folder != null && placed.proxyId == null ? ProxyChoice.of(from, entry) : const ProxyChoice();
    final losesItsProxy = inherited.relay != null || inherited.broken;
    final bringsOwnDetails = folder != null && ownDetailsAsTheHosts(from, folder!.target, entry.id) != null;
    final host =
        placed.changedBy({
              if (losesItsProxy) 'no_proxy': true,
              if (bringsOwnDetails) ...{'identity_id': null, 'key_id': null, 'password': null},
            })
            as HostEntry;
    _taken[host.id] = host;
    referencesOf(host).forEach(_takeById);
    final proxy = from.entry<VaultEntry>(host.proxyId);
    _leaveOutRelayOf(host, host.proxyId);
    if (from.entry<CloudLinkEntry>(entry.cloud?.linkId) case final link? when !links.contains(link)) {
      _leaveOut(link, usedBy: host);
    }
    final routeIsBroken =
        host.jumpHostIds.any((id) => from.entry<HostEntry>(id) == null) ||
        inherited.broken ||
        host.proxyId != null && proxy is! ProxyEntry && proxy is! RelayEntry;
    if (routeIsBroken) withoutTheirRoute.add(host);
  }

  void _takeById(String? id) => _take(from.entry<VaultEntry>(id));

  void _leaveOutRelayOf(VaultEntry entry, String? proxyId) {
    if (from.entry<RelayEntry>(proxyId) case final relay?) _leaveOut(relay, usedBy: entry);
  }

  void _leaveOut(VaultEntry entry, {VaultEntry? usedBy}) {
    final known = _leftOut.putIfAbsent(entry.id, () => (entry: entry, usedBy: []));
    if (usedBy != null) known.usedBy.add(usedBy);
  }
}

List<String?> referencesOf(VaultEntry entry) => switch (entry) {
  HostEntry() => [...entry.jumpHostIds, entry.proxyId, entry.identityId, entry.keyId, entry.startupSnippetId],
  GroupEntry() => [...entry.jumpHostIds, entry.proxyId, entry.identityId, entry.keyId, entry.startupSnippetId],
  IdentityEntry(:final keyId) => [keyId],
  OwnKeyForSharedHostEntry(:final keyId) => [keyId],
  OwnSignInForSharedHostEntry(:final identityId, :final keyId) => [identityId, keyId],
  PortForwardEntry(:final hostId) || DatabaseEntry(:final hostId) => [hostId],
  UnknownEntry(:final data) => [
    for (final value in data.values) ...[if (value is String) value, if (value is List) ...value.whereType<String>()],
  ],
  _ => const [],
};

Map<EntrySecret, String> secretsOf(VaultEntry entry) => {
  for (final (kind, value) in switch (entry) {
    HostEntry(:final password, :final telnet) => [
      (SecretKind.password, password),
      (SecretKind.telnetPassword, telnet?.password),
    ],
    GroupEntry(:final password, :final telnetPassword) => [
      (SecretKind.password, password),
      (SecretKind.telnetPassword, telnetPassword),
    ],
    IdentityEntry(:final password) ||
    ProxyEntry(:final password) ||
    DatabaseEntry(:final password) => [(SecretKind.password, password)],
    KeyEntry(:final privateKey) => [(SecretKind.privateKey, privateKey)],
    _ => const <(SecretKind, String?)>[],
  })
    if (value != null && value.isNotEmpty) (entryId: entry.id, kind: kind): value,
};

Map<String, Object?> _changesOf(
  VaultEntry entry,
  Map<String, String> ids,
  String? Function(SecretKind kind, String? value) ifTicked,
) {
  switch (entry) {
    case HostEntry(:final password, :final telnet):
      final jumps = [for (final id in entry.jumpHostIds) ?ids[id]], keyId = ids[entry.keyId];
      final isInGroup = entry.group.isNotEmpty;
      return {
        ..._through(jumps),
        'no_jump_host': entry.noJumpHost || isInGroup && entry.jumpHostIds.isNotEmpty && jumps.isEmpty,
        'no_proxy': entry.noProxy || isInGroup && entry.proxyId != null && ids[entry.proxyId] == null,
        'proxy_id': ids[entry.proxyId],
        'identity_id': ids[entry.identityId],
        'startup_snippet_id': ids[entry.startupSnippetId] ?? entry.startupSnippetId,
        'key_id': keyId,
        'auth': (keyId == null ? HostAuth.password : HostAuth.key).name,
        'password': ifTicked(SecretKind.password, password),
        if (telnet != null)
          'telnet': {...telnet.toJson(), 'password': ifTicked(SecretKind.telnetPassword, telnet.password)},
        'cloud': null,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };
    case GroupEntry(:final password, :final telnetPassword):
      return {
        ..._through([for (final id in entry.jumpHostIds) ids[id] ?? id]),
        'proxy_id': ids[entry.proxyId],
        'identity_id': ids[entry.identityId],
        'startup_snippet_id': ids[entry.startupSnippetId] ?? entry.startupSnippetId,
        'key_id': ids[entry.keyId],
        'password': ifTicked(SecretKind.password, password),
        'telnet_password': ifTicked(SecretKind.telnetPassword, telnetPassword),
      };
    case DatabaseEntry(:final password, :final hostId):
      return {'host_id': ids[hostId] ?? '', 'password': password == '' ? '' : ifTicked(SecretKind.password, password)};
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
