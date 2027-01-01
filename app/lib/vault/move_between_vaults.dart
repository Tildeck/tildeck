import 'dart:convert';

import '../cloud/cloud_merge.dart';
import '../cloud/cloud_refresher.dart';
import 'clouds_along.dart';
import 'copy_between_vaults.dart';
import 'folder_place.dart';
import 'groups.dart';
import 'host_folders.dart';
import 'host_settings.dart';
import 'models.dart';
import 'own_details_along.dart';
import 'take_back.dart';
import 'usage.dart';
import 'vault.dart';

enum MoveObstacle { newerVersion, differsFromServer }

enum MoveOutcome { moved, changedMeanwhile, cloudNotRead, notStarted, unfinished }

typedef MoveBlock = ({MoveObstacle reason, List<VaultEntry> entries});

typedef _CredentialsAt = ({bool inSource, bool afterMove});

class MovePlan {
  MovePlan.of(this.from, this.target, this._chosen, {this.folder, this.unticked = const {}}) {
    final folder = this.folder;
    hosts = folder == null ? latestOf(from, _chosen) : hostsInGroup(from, folder.path);
    final hostIds = {for (final host in hosts) host.id};
    groups = folder?.inside(from) ?? const [];
    final onHosts = [for (final host in hosts) ...entriesOn(from, host.id)];
    _ownDetails = ownDetailsFor(from, hostIds);
    final hostsWithOwnSignIn = {
      for (final entry in _ownDetails)
        if (entry case OwnSignInForSharedHostEntry(:final hostId)) hostId,
    };
    hostsLosingOwnSignIn = [
      for (final host in hosts)
        if (hostsWithOwnSignIn.contains(host.id) && !_keepsOwnSignIn(host.id)) host,
    ];
    copies = CopyPlan.of(from, [...hosts, ...onHosts], folder: folder);
    _leaving = [...hosts, ...groups, ...onHosts, for (final link in links) ...linkWithItsRefresh(from, link)];
    _leavingIds = {for (final entry in _leaving) entry.id};
    hostsStayingWithoutLink = {
      for (final link in links)
        link: [
          for (final host in hostsOfLink(from, link))
            if (!hostIds.contains(host.id)) host,
        ],
    };
    _hostsSignedInAsTheUser = {
      for (final entry in copies.taken)
        if (from.entry<HostEntry>(entry.id) case final host? when signsInAsTheUser(from, host)) host.id,
    };
    ticked = copies.secrets.toSet().difference(unticked);
    unusedAfterwards = _unusedAfterwards();
    final gone = _leavingIds.union({for (final entry in unusedAfterwards) entry.id});
    staying = EntryUsers.of(from, hostIds, except: gone);
    snippetsLosingHosts = [
      for (final snippet in from.snippets)
        if (snippet.targets.any(hostIds.contains)) snippet,
    ];
    final namesBySecret = _namesBySecret(except: gone);
    _namesLeftBehind = {
      if (target is SharedVault)
        for (final entry in copies.taken)
          for (final MapEntry(key: secret, :value) in secretsOf(entry).entries)
            secret: {
              if (_isDependency(entry)) ...[
                ...EntryUsers.of(from, {entry.id}, except: gone).named.expand((names) => names),
                if (from == from.personal) ..._sharedHostsOpenedWith(entry.id),
              ],
              ...?namesBySecret[value],
            }.toList(),
    };
    final folders = [
      for (final entry in copies.taken)
        if (from.entry<HostEntry>(entry.id) case final host?) ...from.groupChain(host.group),
      if (folder != null) ...from.groupChain(folder.path),
    ];
    _involved = {
      ...folders,
      for (final entry in copies.taken) ?from.entry<VaultEntry>(entry.id),
      for (final (:entry, usedBy: _) in copies.leftOut) entry,
      for (final entry in [..._leaving, ...folders, ...copies.taken])
        for (final id in referencesOf(entry)) ?from.entry<UnknownEntry>(id),
      for (final entry in from.everything.whereType<UnknownEntry>())
        if (_concerns(entry)) entry,
    };
    block = _findBlock();
    _sourceState = _stateOf(
      [..._leaving, ...unusedAfterwards, ..._involved],
      also: [
        _stateOf(copies.taken),
        _stateOf(_ownDetails),
        for (final host in copies.taken.whereType<HostEntry>()) ...[
          _stateOf([?ownDetailsInUse(from, host.id)]),
          ownDetailsAsTheHosts(from, target, host.id),
        ],
        _stateOf(hostsStayingWithoutLink.values.expand((hosts) => hosts)),
        [for (final entry in unusedAfterwards) entry.id],
        staying.named,
        [
          for (final MapEntry(key: secret, value: names) in _namesLeftBehind.entries)
            [secret.entryId, secret.kind.name, names],
        ],
        [for (final snippet in snippetsLosingHosts) snippet.name],
      ],
    );
    _foldersInTarget = _foldersIn(target, except: const {});
  }

  final Vault from;
  final Vault target;
  final Iterable<HostEntry> _chosen;
  final FolderPlace? folder;
  final Set<EntrySecret> unticked;

  late final List<HostEntry> hosts;
  late final List<GroupEntry> groups;
  late final List<VaultEntry> _ownDetails;
  late final List<HostEntry> hostsLosingOwnSignIn;
  late final Set<String> _hostsSignedInAsTheUser;
  late final List<VaultEntry> _leaving;
  late final Set<String> _leavingIds;
  late final CopyPlan copies;
  late final Map<CloudLinkEntry, List<HostEntry>> hostsStayingWithoutLink;
  late final Set<EntrySecret> ticked;
  late final List<VaultEntry> unusedAfterwards;
  late final EntryUsers staying;
  late final List<SnippetEntry> snippetsLosingHosts;
  late final Map<EntrySecret, List<String>> _namesLeftBehind;
  late final Set<VaultEntry> _involved;
  late final MoveBlock? block;
  late final String _sourceState;
  late final String _foldersInTarget;

  List<CloudLinkEntry> get links => copies.links;

  bool _keepsOwnSignIn(String hostId) =>
      ownDetailsInUse(from, hostId) is OwnSignInForSharedHostEntry &&
      (target is SharedVault || ownDetailsAsTheHosts(from, target, hostId) != null);

  bool get isPossible => block == null && copies.chosen.isNotEmpty;

  MovePlan onLatest() => MovePlan.of(from, target, _chosen, folder: folder?.onLatest(target), unticked: unticked);

  bool isSameAs(MovePlan other) => hasSameSource(other) && _foldersInTarget == other._foldersInTarget;

  bool hasSameSource(MovePlan other) => _sourceState == other._sourceState;

  List<VaultEntry> get copiedAndStaying {
    final gone = {for (final entry in unusedAfterwards) entry.id};
    return [
      for (final entry in copies.comingAlong(ticked))
        if (!gone.contains(entry.id)) entry,
    ];
  }

  List<String> namesLeftBehind(EntrySecret secret) =>
      ticked.contains(secret) ? _namesLeftBehind[secret] ?? const [] : const [];

  List<EntrySecret> get lostSecrets {
    final carried = {
      for (final entry in copies.taken)
        for (final MapEntry(key: secret, :value) in secretsOf(entry).entries)
          if (ticked.contains(secret)) value,
    };
    return [
      for (final entry in [..._leaving, ...unusedAfterwards])
        for (final MapEntry(key: secret, :value) in secretsOf(entry).entries)
          if (!ticked.contains(secret) && !(entry is GroupEntry && folder!.merges && carried.contains(value))) secret,
    ];
  }

  List<HostEntry> get hostsSigningInByFolder => [
    for (final entry in copies.taken)
      if (entry is HostEntry && (_fallsToFolder(entry, telnet: false) || _fallsToFolder(entry, telnet: true))) entry,
  ];

  bool _fallsToFolder(HostEntry host, {required bool telnet}) {
    if (telnet ? !host.isTelnet && host.telnet == null : !host.isSsh) return false;
    if (!telnet && ownDetailsAsTheHosts(from, target, host.id) != null) return false;
    final signedInAsTheUser = !telnet && _hostsSignedInAsTheUser.contains(host.id);
    if (signedInAsTheUser && target is SharedVault) return false;
    final mine = telnet ? _telnetSignInAt : _signInAt;
    final own = mine(host);
    if (own.afterMove) return false;
    if (folder?.merges ?? true) {
      return target.groupChain(host.group).any((group) => _givesSignIn(group, telnet: telnet));
    }
    final levels = [own, ..._movedFoldersOver(host).map(mine)];
    final before = signedInAsTheUser ? 0 : levels.indexWhere((level) => level.inSource);
    return before >= 0 && levels.indexWhere((level) => level.afterMove) > before;
  }

  Iterable<GroupEntry> _movedFoldersOver(HostEntry host) {
    final group = canonicalGroup(host.group);
    return [
      for (final path in [group, ...ancestorsOf(group).reversed])
        ...copies.taken.whereType<GroupEntry>().where((group) => canonicalGroup(group.name) == path),
    ];
  }

  String _foldersIn(Vault target, {required Set<String> except}) => switch (folder) {
    null => '',
    FolderPlace(:final to, :final merges) => _stateOf(
      [
        for (final group in target.groups)
          if (isInGroup(to, group.name) && !except.contains(group.id)) group,
        if (!merges)
          for (final host in target.hosts)
            if (isInGroup(to, host.group) && !except.contains(host.id)) host,
      ],
      also: [to, merges],
    ),
  };

  bool _givesSignIn(GroupEntry group, {required bool telnet}) => telnet
      ? group.telnetPassword != null
      : target.entry<IdentityEntry>(group.identityId) != null || group.password != null || group.keyId != null;

  _CredentialsAt _signInAt(VaultEntry entry) {
    final (identityId, password, keyId) = switch (entry) {
      HostEntry(isSsh: true) => (entry.identityId, entry.password, entry.auth == HostAuth.key ? entry.keyId : null),
      GroupEntry(:final identityId, :final password, :final keyId) => (identityId, password, keyId),
      _ => (null, null, null),
    };
    final hasIdentity = from.entry<IdentityEntry>(identityId) != null;
    return (
      inSource: hasIdentity || password != null || keyId != null,
      afterMove:
          hasIdentity ||
          ticked.contains((entryId: entry.id, kind: SecretKind.password)) ||
          ticked.contains((entryId: keyId ?? '', kind: SecretKind.privateKey)),
    );
  }

  _CredentialsAt _telnetSignInAt(VaultEntry entry) {
    final (password, kind) = switch (entry) {
      HostEntry(isTelnet: true, :final password) => (password, SecretKind.password),
      HostEntry(:final telnet) => (telnet?.password, SecretKind.telnetPassword),
      GroupEntry(:final telnetPassword) => (telnetPassword, SecretKind.telnetPassword),
      _ => (null, SecretKind.telnetPassword),
    };
    return (inSource: password != null, afterMove: ticked.contains((entryId: entry.id, kind: kind)));
  }

  Iterable<String> _sharedHostsOpenedWith(String keyId) => [
    for (final choice in from.personal.ownKeysForSharedHosts)
      if (choice.keyId == keyId) ?from.personal.placeOf('${choice.vault}/${choice.hostId}')?.host.name,
  ];

  Map<String, Set<String>> _namesBySecret({required Set<String> except}) {
    final found = <String, Set<String>>{};
    void note(String? secret, String? name) {
      if (secret != null && secret.isNotEmpty && name != null) (found[secret] ??= {}).add(name);
    }

    for (final entry in from.everything.where((entry) => !except.contains(entry.id))) {
      switch (entry) {
        case HostEntry(:final name):
          final signIn = SignIn.of(from, entry);
          note(signIn.password, name);
          note(from.entry<KeyEntry>(signIn.keyId)?.privateKey, name);
          note(SignIn.of(from, entry.overTelnet).password, name);
        case DatabaseEntry(:final password, :final hostId):
          note(password, from.entry<HostEntry>(hostId)?.name);
        case IdentityEntry(:final password, :final name, :final keyId):
          note(password, name);
          note(from.entry<KeyEntry>(keyId)?.privateKey, name);
        case ProxyEntry(:final password, :final name):
          note(password, name);
        case OwnKeyForSharedHostEntry(:final vault, :final hostId, :final keyId):
          note(from.entry<KeyEntry>(keyId)?.privateKey, from.personal.placeOf('$vault/$hostId')?.host.name);
        case OwnSignInForSharedHostEntry(:final vault, :final hostId, :final password, :final keyId):
          final name = from.personal.placeOf('$vault/$hostId')?.host.name;
          note(password, name);
          note(from.entry<KeyEntry>(keyId)?.privateKey, name);
        default:
      }
    }
    return found;
  }

  bool _concerns(UnknownEntry entry) {
    if (referencesOf(entry).any(_leavingIds.contains)) return true;
    final path = switch ((entry.type, entry.data)) {
      (HostEntry.recordType, {'group': final String group}) => canonicalGroup(group),
      (GroupEntry.recordType, {'name': final String name}) => canonicalGroup(name),
      _ => '',
    };
    if (path.isEmpty) return false;
    return folder != null && isInGroup(folder!.path, path) ||
        entry.type == GroupEntry.recordType && hosts.any((host) => isInGroup(path, host.group));
  }

  static bool _isDependency(VaultEntry entry) => entry is KeyEntry || entry is IdentityEntry || entry is ProxyEntry;

  List<VaultEntry> _unusedAfterwards() {
    final copied = copies.copiedIds(ticked);
    final anyHostOffersKeys = from.hosts.any(
      (host) => !_leavingIds.contains(host.id) && SessionSettings.of(from, host).agentForwarding,
    );
    bool isCarriedWhole(VaultEntry entry) =>
        secretsOf(entry).keys.every(ticked.contains) &&
        referencesOf(entry).every((id) => copied.contains(id) || from.entry<VaultEntry>(id) == null);
    final going = {
      for (final entry in copies.taken)
        if (_isDependency(entry) && !(entry is KeyEntry && anyHostOffersKeys))
          if (isCarriedWhole(entry)) entry.id,
    };
    final others = from.everything.where((entry) => !_leavingIds.contains(entry.id)).toList();
    while (true) {
      final used = {
        for (final entry in others)
          if (!going.contains(entry.id)) ...referencesOf(entry),
      }.intersection(going);
      if (used.isEmpty) break;
      going.removeAll(used);
    }
    return [
      for (final entry in copies.taken)
        if (going.contains(entry.id)) entry,
    ];
  }

  MoveBlock? _findBlock() {
    final involved = {
      for (final entry in _leaving) entry.id: entry,
      for (final entry in _involved) entry.id: entry,
    }.values;
    final newer = [
      for (final entry in involved)
        if (entry is UnknownEntry || entry.newerFields.isNotEmpty) entry,
    ];
    if (newer.isNotEmpty) return (reason: MoveObstacle.newerVersion, entries: newer);
    final unsettled = [
      for (final entry in involved)
        if (!from.isSettled(entry)) entry,
    ];
    return unsettled.isEmpty ? null : (reason: MoveObstacle.differsFromServer, entries: unsettled);
  }

  static String _stateOf(Iterable<VaultEntry> entries, {Object? also}) => jsonEncode([
    for (final entry in {...entries}) [entry.id, entry.type, entry.newerFields, entry.dataJson()],
    also,
  ]);

  Future<MachinesByLink> _readClouds() async {
    final refresher = CloudRefresher.of(from);
    final machines = <String, Set<String>>{};
    Future<void> read(CloudLinkEntry link) async {
      try {
        final listing = await refresher.list(link);
        if (listing.isWhole) machines[link.id] = {for (final machine in listing.machines) machine.id};
      } catch (_) {}
    }

    await Future.wait(links.map(read));
    return machines;
  }

  Future<MoveOutcome> carryOut({void Function(List<CloudLinkEntry> links)? onNotRead}) async {
    final personal = from.personal;
    Future<bool> isFresh() async =>
        (await personal.refreshNow?.call() ?? const {}).containsAll({personal, from, target});
    Future<bool> copiesAreSentAndReadAgain() async => await isFresh() && await isFresh();

    final listed = await _readClouds();
    final notRead = [
      for (final link in links)
        if (!listed.containsKey(link.id)) link,
    ];
    if (notRead.isNotEmpty) {
      onNotRead?.call(notRead);
      return MoveOutcome.cloudNotRead;
    }

    final MovePlan latest;
    try {
      if (!await isFresh()) return MoveOutcome.notStarted;
      for (final save in [...personal.beforeMovingHosts]) {
        await save();
      }
      latest = onLatest();
      if (!latest.isPossible || !latest.isSameAs(this)) return MoveOutcome.changedMeanwhile;
    } catch (_) {
      return MoveOutcome.notStarted;
    }

    final placed = latest.copies.copiesInto(target, ticked, reusesSame: true, listed: listed);
    final newRefs = {for (final host in hosts) from.refTo(host.id): target.refTo(placed.ids[host.id]!)};
    try {
      await target.putAllOrNone(
        placed.entries,
        startingDeleted: placed.deletedIds,
        togetherWith: placed.ownDetails.isEmpty ? null : () => personal.putAllOrNone(placed.ownDetails),
      );
    } catch (_) {
      return MoveOutcome.notStarted;
    }
    try {
      if (!await copiesAreSentAndReadAgain()) return MoveOutcome.unfinished;
      final now = MovePlan.of(from, target, _chosen, folder: latest.folder, unticked: unticked);
      final mayDelete =
          now.block == null &&
          [...placed.entries, ...placed.reused].every((copy) => _isSafelyIn(target, copy)) &&
          placed.ownDetails.every((details) => _isSafelyIn(personal, details)) &&
          placed.deletedIds.every((id) => target.isDeleted(id) && !target.isWaiting(id)) &&
          now.hasSameSource(latest) &&
          now._foldersIn(target, except: {for (final copy in placed.entries) copy.id}) == latest._foldersInTarget;
      if (!mayDelete) return MoveOutcome.unfinished;
      personal.hostsMoved(newRefs);
      await from.putAllOrNone(
        [if (from == personal) ..._repointed(personal, newRefs)],
        deleting: [for (final entry in _leaving) entry.id, for (final entry in latest.unusedAfterwards) entry.id],
        togetherWith: from == personal
            ? null
            : () => personal.putAllOrNone(
                _repointed(personal, newRefs),
                deleting: [for (final entry in latest._ownDetails) entry.id],
              ),
      );
    } catch (_) {
      return MoveOutcome.unfinished;
    }
    return MoveOutcome.moved;
  }

  static bool _isSafelyIn(Vault vault, VaultEntry copy) {
    final there = vault.entry<VaultEntry>(copy.id);
    return there != null &&
        sameData(there.dataJson(), copy.dataJson()) &&
        vault.isSettled(there) &&
        !vault.isWaiting(copy.id);
  }
}

List<VaultEntry> _repointed(PersonalVault personal, Map<String, String> refs) => [
  for (final entry in personal.everything)
    if (entry
        case ConnectionLogEntry(:final hostId?) || CommandHistoryEntry(:final hostId) || SessionLogEntry(:final hostId)
        when refs.containsKey(hostId))
      entry.changedBy({'host_id': refs[hostId]})
    else if (entry case WorkspaceEntry(:final hostIds) when hostIds.any(refs.containsKey))
      entry.changedBy({
        'host_ids': [for (final id in hostIds) refs[id] ?? id],
      }),
];
