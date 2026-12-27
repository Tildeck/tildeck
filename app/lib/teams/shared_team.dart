import 'dart:convert';

import 'package:tildeck_api/api.dart' as api;

import '../vault/vault.dart';
import 'team_crypto.dart';
import 'team_event.dart';
import 'team_log.dart';

enum TeamProblem { serverWentBack, brokenList, needsNewerApp, otherKeysOfMember, addedBySomeoneElse, notOnServer }

enum SharedVaultProblem { otherKey, notOnServer, full }

class SharedTeam {
  SharedTeam(
    this.log, {
    required this.account,
    required this.restoreNumber,
    List<TeamLog>? beforeRestores,
    Map<String, Set<String>>? removedPeopleWithKey,
    Set<String>? toCompareAfterRestore,
    Map<String, Map<String, TeamRole>>? rolesToGive,
    Set<String>? toRemove,
  }) : beforeRestores = beforeRestores ?? [],
       removedPeopleWithKey = removedPeopleWithKey ?? {},
       toCompareAfterRestore = toCompareAfterRestore ?? {},
       rolesToGive = rolesToGive ?? {},
       toRemove = toRemove ?? {};

  TeamLog log;
  final String account;
  String restoreNumber;

  final List<TeamLog> beforeRestores;
  final Map<String, Set<String>> removedPeopleWithKey;
  final Set<String> toCompareAfterRestore;
  final Map<String, Map<String, TeamRole>> rolesToGive;
  final Set<String> toRemove;

  final vaults = <String, SharedVault>{};
  final vaultProblems = <String, SharedVaultProblem>{};
  TeamProblem? problem;
  api.TeamSummary? served;

  Team get team => log.team;
  String get id => team.id;
  bool get isOver => team.deleted || !team.members.containsKey(account);
  bool get isGone => isOver && problem != TeamProblem.serverWentBack && vaults.isEmpty;
  bool get isOwner => team.owners.contains(account);

  Set<String> get vaultIds => {...vaults.keys, ...vaultProblems.keys};

  TeamRole? roleIn(String vault, [String? of]) => team.deleted ? null : team.vaults[vault]?.access[of ?? account];

  TeamRole roleOfCopy(String vault) =>
      [
        for (final log in [log, ...beforeRestores.reversed]) ?log.team.vaults[vault]?.access[account],
      ].firstOrNull ??
      TeamRole.reader;

  bool get mayInvite => !isOver && (isOwner || team.vaults.values.any((vault) => vault.isManager(account)));

  List<api.AccessNotice> noticesIn(String vault) => [
    for (final notice in served?.notices ?? const <api.AccessNotice>[])
      if (notice.vaultId == vault) notice,
  ];

  api.TeamPerson? person(String account) => served?.people.where((person) => person.accountId == account).firstOrNull;

  Set<String> checksOf(String vault, int generation) => {
    for (final log in [log, ...beforeRestores])
      for (final (vault: id, :state) in log.vaultStates)
        if (id == vault && state.generation == generation) state.check,
  };

  Set<String> removedPeopleWithKeyOf(String vault) => removedPeopleWithKey[vault] ?? const {};

  void letStay(String vault, Set<String> accounts) =>
      _setRemovedPeopleWithKey(vault, removedPeopleWithKeyOf(vault).difference(accounts));

  void _setRemovedPeopleWithKey(String vault, Set<String> people) =>
      people.isEmpty ? removedPeopleWithKey.remove(vault) : removedPeopleWithKey[vault] = people;

  void follow(TeamLog next) {
    final checks = team.vaults.map((vault, state) => MapEntry(vault, state.check));
    for (final change in next.changes.skip(log.events.length)) {
      if (change case SetVault(:final vault, :final state) when checks[vault] != state.check) {
        checks[vault] = state.check;
        _setRemovedPeopleWithKey(vault, removedPeopleWithKeyOf(vault).intersection({...state.access.keys}));
      }
    }
    log = next;
    removedPeopleWithKey.removeWhere((vault, _) => !team.vaults.containsKey(vault));
    toRemove.removeWhere((account) => !team.members.containsKey(account));
  }

  void goOnFrom(TeamLog restored, String restoreNumber) {
    final own = log, before = {...removedPeopleWithKey};
    removedPeopleWithKey.clear();
    for (final MapEntry(key: vault, value: SharedVaultState(:check)) in restored.team.vaults.entries) {
      final undecided = before[vault] ?? const <String>{};
      _setRemovedPeopleWithKey(vault, {
        if (own.team.vaults[vault]?.check == check) ...undecided,
        for (final log in [own, restored])
          for (final (vault: id, :state) in log.vaultStates)
            if (id == vault && state.check == check)
              for (final holder in state.access.keys)
                if (holder != account && (undecided.contains(holder) || _wasTakenOff(own, vault, holder))) holder,
      });
    }
    beforeRestores.add(own);
    log = restored;
    this.restoreNumber = restoreNumber;
    problem = null;
    toCompareAfterRestore.addAll(vaults.keys.where(restored.team.vaults.containsKey));
  }

  static bool _wasTakenOff(TeamLog own, String vault, String holder) {
    if (!own.team.knownKeys.containsKey(holder)) return false;
    if (!own.team.members.containsKey(holder)) return true;
    final states = [
      for (final (vault: id, :state) in own.vaultStates)
        if (id == vault) state,
    ];
    return states.any((state) => state.access.containsKey(holder)) && !states.last.access.containsKey(holder);
  }

  static List<Object> _eventsJson(TeamLog log) => [
    for (final event in log.events) [base64.encode(event.bytes), base64.encode(event.signature)],
  ];

  static TeamLog _logFrom(TeamCrypto crypto, Object? json) => TeamLog.replay(crypto, [
    for (final event in (json as List).cast<List<dynamic>>())
      SignedTeamEvent(base64.decode(event[0] as String), base64.decode(event[1] as String)),
  ]);

  Map<String, Object> toJson() => {
    'events': _eventsJson(log),
    'restore_number': restoreNumber,
    'before_restores': [for (final log in beforeRestores) _eventsJson(log)],
    'removed_people_with_key': removedPeopleWithKey.map((vault, people) => MapEntry(vault, [...people])),
    'to_compare_after_restore': [...toCompareAfterRestore],
    'roles_to_give': rolesToGive.map(
      (account, roles) => MapEntry(account, roles.map((vault, role) => MapEntry(vault, role.name))),
    ),
    'to_remove': [...toRemove],
  };

  static SharedTeam fromJson(TeamCrypto crypto, String account, Map<String, dynamic> j) => SharedTeam(
    _logFrom(crypto, j['events']),
    account: account,
    restoreNumber: j['restore_number'] as String,
    beforeRestores: [for (final log in j['before_restores'] as List) _logFrom(crypto, log)],
    removedPeopleWithKey: (j['removed_people_with_key'] as Map<String, dynamic>).map(
      (vault, people) => MapEntry(vault, {...(people as List).cast()}),
    ),
    toRemove: {...(j['to_remove'] as List).cast()},
    toCompareAfterRestore: {...(j['to_compare_after_restore'] as List).cast()},
    rolesToGive: (j['roles_to_give'] as Map<String, dynamic>).map(
      (account, roles) => MapEntry(
        account,
        (roles as Map<String, dynamic>).map((vault, role) => MapEntry(vault, TeamRole.values.byName(role as String))),
      ),
    ),
  );
}
