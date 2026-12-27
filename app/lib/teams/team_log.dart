import 'team_crypto.dart';
import 'team_event.dart';

class ServerWentBack implements Exception {
  const ServerWentBack();
}

const _mostMembers = 100;
const _mostVaults = 50;

class Team {
  const Team._({
    required this.id,
    required this.number,
    required this.head,
    required this.name,
    required this.members,
    required this.owners,
    required this.vaults,
    required this.knownKeys,
    required this.addedBy,
    required this._deletedVaults,
    required this.deleted,
  });

  final String id;
  final int number;
  final String head;
  final String name;
  final Map<String, PublicMemberKeys> members;
  final Set<String> owners;
  final Map<String, SharedVaultState> vaults;
  final Map<String, PublicMemberKeys> knownKeys;
  final Map<String, ({String account, PublicMemberKeys keys})> addedBy;
  final Set<String> _deletedVaults;
  final bool deleted;

  static Team _start(TeamCrypto crypto, SignedTeamEvent signed) {
    final event = TeamEvent.decode(signed.bytes);
    if (event is! FirstTeamEvent) throw const BrokenTeamList('not the first event');
    final keys = event.change.keys;
    _checkSignature(crypto, keys, signed);
    final id = crypto.eventHash(signed.bytes);
    return Team._(
      id: id,
      number: 1,
      head: id,
      name: event.change.name,
      members: Map.unmodifiable({event.account: keys}),
      owners: Set.unmodifiable({event.account}),
      vaults: const {},
      knownKeys: Map.unmodifiable({event.account: keys}),
      addedBy: Map.unmodifiable({event.account: (account: event.account, keys: keys)}),
      deletedVaults: const {},
      deleted: false,
    );
  }

  Team _follow(TeamCrypto crypto, SignedTeamEvent signed) {
    final event = TeamEvent.decode(signed.bytes);
    if (event is! LaterTeamEvent) throw const BrokenTeamList('a list has one first event');
    _require(event.team == id && event.number == number + 1 && event.previous == head, 'not the next event');
    _require(!deleted, 'the team was deleted');
    final authorKeys = members[event.account];
    if (authorKeys == null) throw const BrokenTeamList('the author is not a member');
    _checkSignature(crypto, authorKeys, signed);
    return _changed(event.account, event.change)._with(number: event.number, head: crypto.eventHash(signed.bytes));
  }

  static void _checkSignature(TeamCrypto crypto, PublicMemberKeys keys, SignedTeamEvent signed) =>
      _require(crypto.eventSignatureHolds(keys, signed.bytes, signed.signature), 'the signature does not hold');

  static void _require(bool holds, String rule) {
    if (!holds) throw BrokenTeamList(rule);
  }

  Team _changed(String author, TeamChange change) {
    final isOwner = owners.contains(author);
    void onlyOwners() => _require(isOwner, 'only owners make this change');
    switch (change) {
      case CreateTeam():
        throw const BrokenTeamList('a team is created once');
      case AddMember(:final account, :final keys):
        _require(
          isOwner || vaults.values.any((vault) => vault.isManager(author)),
          'only owners and managers add members',
        );
        _require(!members.containsKey(account), 'already a member');
        _require((knownKeys[account] ?? keys) == keys, 'a former member with other keys');
        _require(members.length < _mostMembers, 'the most members a team can have');
        return _with(
          members: {...members, account: keys},
          knownKeys: {...knownKeys, account: keys},
          addedBy: {...addedBy, account: (account: author, keys: members[author]!)},
        );
      case SetVault(:final vault, :final state):
        final before = vaults[vault];
        if (before == null) throw const BrokenTeamList('no such vault');
        _require(isOwner || before.isManager(author), 'only owners and managers set a vault');
        _checkGeneration(author, before, state);
        return _withVault(vault, state);
      case RenameTeam(:final name):
        onlyOwners();
        return _with(name: name);
      case DeleteTeam():
        onlyOwners();
        return _with(deleted: true);
      case RemoveMember(:final account):
        onlyOwners();
        _require(members.containsKey(account), 'not a member');
        _require(!owners.contains(account), 'an owner cannot be removed');
        _require(!vaults.values.any((vault) => vault.access.containsKey(account)), 'a vault names the member');
        return _with(members: {...members}..remove(account));
      case AddOwner(:final account):
        onlyOwners();
        _require(members.containsKey(account) && !owners.contains(account), 'not a member to promote');
        _require(vaults.values.every((vault) => vault.isManager(account)), 'not a manager of every vault');
        return _with(owners: {...owners, account});
      case RemoveOwner(:final account):
        onlyOwners();
        _require(owners.contains(account), 'not an owner');
        _require(owners.length > 1, 'a team always has an owner');
        return _with(owners: {...owners}..remove(account));
      case CreateVault(:final vault, :final state):
        onlyOwners();
        _require(!vaults.containsKey(vault) && !_deletedVaults.contains(vault), 'the vault exists or existed');
        _require(state.generation == 1, 'generations are counted from 1');
        _require(vaults.length < _mostVaults, 'the most shared vaults a team can have');
        return _withVault(vault, state);
      case DeleteVault(:final vault):
        onlyOwners();
        _require(vaults.containsKey(vault), 'no such vault');
        return _with(vaults: {...vaults}..remove(vault), deletedVaults: {..._deletedVaults, vault});
    }
  }

  static void _checkGeneration(String author, SharedVaultState before, SharedVaultState after) {
    final someoneLosesAccess = before.access.entries.any(
      (entry) => takesAccessAway(entry.value, after.access[entry.key]),
    );
    if (after.generation == before.generation) {
      _require(after.check == before.check, 'another key needs another generation');
      _require(!someoneLosesAccess, 'losing access needs a new key');
    } else {
      _require(after.generation == before.generation + 1, 'not the next generation');
      _require(after.check != before.check, 'a new generation needs a new key');
      _require(after.isManager(author), 'only a manager who stays gives a new key');
    }
  }

  Team _withVault(String vault, SharedVaultState state) {
    _require(state.access.keys.every(members.containsKey), 'a vault names only members');
    _require(owners.every(state.isManager), 'every owner is a manager');
    return _with(vaults: {...vaults, vault: state});
  }

  Team _with({
    int? number,
    String? head,
    String? name,
    Map<String, PublicMemberKeys>? members,
    Set<String>? owners,
    Map<String, SharedVaultState>? vaults,
    Map<String, PublicMemberKeys>? knownKeys,
    Map<String, ({String account, PublicMemberKeys keys})>? addedBy,
    Set<String>? deletedVaults,
    bool? deleted,
  }) => Team._(
    id: id,
    number: number ?? this.number,
    head: head ?? this.head,
    name: name ?? this.name,
    members: members == null ? this.members : Map.unmodifiable(members),
    owners: owners == null ? this.owners : Set.unmodifiable(owners),
    vaults: vaults == null ? this.vaults : Map.unmodifiable(vaults),
    knownKeys: knownKeys == null ? this.knownKeys : Map.unmodifiable(knownKeys),
    addedBy: addedBy == null ? this.addedBy : Map.unmodifiable(addedBy),
    deletedVaults: deletedVaults ?? _deletedVaults,
    deleted: deleted ?? this.deleted,
  );
}

class TeamLog {
  const TeamLog._(this._crypto, this.events, this.team);

  final TeamCrypto _crypto;
  final List<SignedTeamEvent> events;
  final Team team;

  static TeamLog replay(TeamCrypto crypto, List<SignedTeamEvent> events) {
    if (events.isEmpty) throw const BrokenTeamList('no events');
    return TeamLog._(
      crypto,
      List.unmodifiable([events.first]),
      Team._start(crypto, events.first),
    ).followedBy(events.skip(1));
  }

  static TeamLog create(TeamCrypto crypto, {required String name, required String account, required MemberKeys keys}) {
    final event = FirstTeamEvent(
      random: crypto.randomText(),
      account: account,
      change: CreateTeam(name, keys.public),
    ).encode();
    return replay(crypto, [SignedTeamEvent(event, crypto.signEvent(keys, event))]);
  }

  TeamLog withChange(TeamChange change, {required String account, required MemberKeys keys}) {
    final event = LaterTeamEvent(
      number: team.number + 1,
      team: team.id,
      previous: team.head,
      account: account,
      change: change,
    ).encode();
    return followedBy([SignedTeamEvent(event, _crypto.signEvent(keys, event))]);
  }

  TeamLog continuedBy(List<SignedTeamEvent> fromServer) {
    if (fromServer.length < events.length) throw const ServerWentBack();
    for (final (index, event) in events.indexed) {
      if (!event.sameAs(fromServer[index])) throw const ServerWentBack();
    }
    return followedBy(fromServer.skip(events.length));
  }

  Iterable<TeamChange> get changes => events.map((event) => TeamEvent.decode(event.bytes).change);

  Iterable<({String vault, SharedVaultState state})> get vaultStates sync* {
    for (final change in changes) {
      switch (change) {
        case CreateVault(:final vault, :final state) || SetVault(:final vault, :final state):
          yield (vault: vault, state: state);
        default:
      }
    }
  }

  TeamLog followedBy(Iterable<SignedTeamEvent> later) => later.isEmpty
      ? this
      : TeamLog._(
          _crypto,
          List.unmodifiable([...events, ...later]),
          later.fold(team, (team, event) => team._follow(_crypto, event)),
        );
}
