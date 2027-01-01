import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;
import 'package:tildeck_api/api.dart' as api;

import '../sync/sync_engine.dart';
import '../sync/sync_server.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/vault_crypto.dart' show VaultCrypto;
import '../vault/when_unlocked.dart';
import 'shared_team.dart';
import 'team_crypto.dart';
import 'team_event.dart';
import 'team_log.dart';
import 'team_member.dart';
import 'team_store.dart';

part 'team_actions.dart';

enum TeamsState { unknown, unavailable, unreadable, off, on, otherKeysOnServer, otherAccountOnServer }

class _Outdated implements Exception {
  const _Outdated();
}

typedef TeamContact = ({String account, Set<String> addresses, bool compared, bool otherKeys});

class Teams extends ChangeNotifier {
  Teams(this.vault, this.engine) : _store = TeamStore(vault) {
    engine.afterOwnVault = _exchange;
    vault
      ..refreshNow = _refreshNow
      ..beforeForgettingKey = _lockAll
      ..onOtherAccount = _forgetAll
      ..addListener(_onVault);
    _onVault();
  }

  final PersonalVault vault;
  final SyncEngine engine;
  final TeamStore _store;

  final _teams = <String, SharedTeam>{};
  final unopened = <String, TeamProblem>{};
  final _ended = <EndedAccess>[];
  TeamsState state = TeamsState.unknown;
  List<api.ReceivedInvitation> received = const [];
  List<api.SentInvitation> sent = const [];

  String? _account;
  TeamMember? _member;
  String? _loadedFor;

  String? get account => _account;
  Iterable<SharedTeam> get all => _isOpen && _loadedFor == vault.vaultId ? _teams.values : const [];
  List<SharedTeam> get teams => [
    for (final team in all)
      if (!team.isGone) team,
  ];
  SharedTeam? team(String id) => _teams[id];
  Future<bool> get hasCopies => _store.hasVaults;
  List<EndedAccess> get ended => List.unmodifiable(_ended);

  List<SharedVault> get vaults => [
    for (final team in teams)
      for (final vault in team.vaults.values)
        if (vault.status == VaultStatus.unlocked) vault,
  ];

  TeamCrypto get _crypto => TeamCrypto(vault.crypto.sodium);

  Future<void> _turns = Future.value();
  Future<void> _loading = Future.value();
  Object _unlock = Object();
  Object? _turnsUnlock;

  Future<T> _inTurn<T>(Future<T> Function() step) {
    final result = _turns.then((_) {
      _turnsUnlock = _unlock;
      return step();
    });
    _turns = result.then((_) {}, onError: (_) {});
    return result;
  }

  @visibleForTesting
  Future<void> get idle => _turns;

  bool get _isOpen => vault.status == VaultStatus.unlocked;

  Future<void> whenOpen() async {
    do {
      await vault.whenUnlocked();
      await _loading;
    } while (!_isOpen);
  }

  VaultStatus? _statusBefore;

  void _onVault() {
    final before = _statusBefore;
    _statusBefore = vault.status;
    if (_isOpen) {
      if (_loadedFor != vault.vaultId) {
        _loading = _inTurn(_load).then((_) {}, onError: (_) {});
      } else if (before == VaultStatus.locked) {
        _teams.values.forEach(_openVaults);
        notifyListeners();
      }
    } else if (vault.status == VaultStatus.missing &&
        (before == VaultStatus.locked || before == VaultStatus.unlocked)) {
      _forgetAll();
    }
  }

  Future<void> _load() async {
    if (!_isOpen || _loadedFor == vault.vaultId) return;
    if (_loadedFor != null) await _deleteCopies();
    final personal = vault.vaultId;
    final stored = await _store.load(_crypto);
    if (!_isOpen || vault.vaultId != personal) return;
    _loadedFor = personal;
    if (stored == null) {
      await _store.deleteAll();
    } else {
      _account = stored.account;
      _ended.addAll(stored.ended);
      final left = <SharedTeam>[];
      for (final team in stored.teams) {
        if (_joinedAs(stored.account, team.id).isEmpty) {
          left.add(team);
        } else {
          _teams[team.id] = team;
          _openVaults(team);
        }
      }
      for (final copy in [for (final team in left) ...team.vaults.values]) {
        await copy.deleteFromDevice();
      }
    }
    notifyListeners();
  }

  void _attach(SharedVault shared) => shared.addListener(_onSharedVault);

  @override
  void notifyListeners() {
    vault.showShared(vaults);
    super.notifyListeners();
  }

  void _onSharedVault() {
    notifyListeners();
    if (!_exchanging && vaults.any((vault) => vault.waitingChanges > 0)) engine.syncSoon();
  }

  void _openVaults(SharedTeam team) {
    for (final MapEntry(key: id, value: shared) in team.vaults.entries) {
      if (!team.checksOf(id, shared.generation).any((check) => shared.open(check: check))) {
        team.vaultProblems[id] = SharedVaultProblem.otherKey;
      }
      shared.role = team.roleOfCopy(id);
      _attach(shared);
    }
  }

  void _lockAll() {
    for (final team in _teams.values) {
      team.served = null;
      for (final shared in team.vaults.values) {
        shared
          ..removeListener(_onSharedVault)
          ..lock();
      }
    }
    received = const [];
    sent = const [];
    state = TeamsState.unknown;
    _member = null;
    _unlock = Object();
    super.notifyListeners();
  }

  List<SharedVault> _forget() {
    final copies = [for (final team in _teams.values) ...team.vaults.values];
    _lockAll();
    _teams.clear();
    unopened.clear();
    _ended.clear();
    _account = null;
    vault.showShared(const []);
    _loadedFor = null;
    return copies;
  }

  void _forgetAll() {
    final copies = _forget();
    _inTurn(() async {
      for (final copy in copies) {
        await copy.flush();
      }
      await _store.deleteAll();
    }).ignore();
  }

  Future<void> _deleteCopies() async {
    for (final copy in _forget()) {
      await copy.deleteFromDevice();
    }
    await _store.deleteAll();
  }

  Future<void> _save() async {
    final account = _account;
    if (account == null || !_isOpen) return;
    _isSaved = false;
    await _store.save(StoredTeams(account: account, teams: _teams.values.toList(), ended: _ended));
    _isSaved = true;
  }

  List<JoinedTeamEntry> _joinedAs(String account, String team) {
    if (!_isOpen) throw StateError('the vault was locked');
    return [
      for (final entry in vault.joinedTeams)
        if (entry.ownAccount == account && entry.team == team) entry,
    ];
  }

  TeamContact? contact(String account) {
    final known = [
      for (final entry in vault.teamContacts)
        if (entry.ownAccount == _account && entry.account == account) entry,
    ];
    if (known.isEmpty) return null;
    final servedAddresses = {
      for (final team in _teams.values) ?team.person(account)?.email,
      for (final invitation in received)
        if (invitation.invitedBy.accountId == account) invitation.invitedBy.email,
      for (final invitation in sent)
        if (invitation.acceptedBy?.accountId == account) invitation.email,
    };
    final addresses = {...known.map((entry) => entry.address), ...servedAddresses}..remove('');
    final sharedAddress = vault.teamContacts.any(
      (entry) => entry.ownAccount == _account && entry.account != account && addresses.contains(entry.address),
    );
    return (
      account: account,
      addresses: addresses,
      compared: known.any((entry) => entry.compared) && addresses.length <= 1 && !sharedAddress,
      otherKeys: known.any((entry) => entry.keys != known.first.keys),
    );
  }

  bool _isKnownWithOtherKeys(String account, PublicMemberKeys keys) =>
      vault.teamContacts.any((entry) => entry.ownAccount == _account && entry.account == account && entry.keys != keys);

  String securityNumberOf(String account, PublicMemberKeys keys) => _crypto.securityNumber(account, keys);

  String? get ownSecurityNumber => switch (_member) {
    final member? => _crypto.securityNumber(member.account, member.keys.public),
    null => null,
  };

  final _refreshed = <String>{};

  Future<Set<Vault>> _refreshNow() async {
    final before = engine.lastSynced;
    _refreshed.clear();
    await engine.sync();
    return {
      if (engine.problem == null) vault,
      if (engine.lastSynced != before)
        for (final shared in vaults)
          if (_refreshed.contains(shared.vaultId) && isInOrder(shared)) shared,
    };
  }

  bool isInOrder(SharedVault shared) => switch (_teams[shared.team]) {
    final team? =>
      vault.account != null &&
          state == TeamsState.on &&
          team.problem == null &&
          !team.isOver &&
          team.vaults[shared.vaultId] == shared &&
          !team.vaultProblems.containsKey(shared.vaultId) &&
          !team.toCompareAfterRestore.contains(shared.vaultId) &&
          !waitsForOthers(team, shared.vaultId),
    null => false,
  };

  bool _exchanging = false;
  bool _isSaved = true;

  void _changed() => notifyListeners();

  Future<void> _exchange(SyncServer server, SyncAccount signIn) => _inTurn(() async {
    _exchanging = true;
    try {
      await _load();
      if (!_isOpen) return;
      await _exchangeWith(server, signIn);
    } on StateError {
      return;
    } on TeamCopiesUnreadable {
      state = TeamsState.unreadable;
    } on OtherMemberKeysOnServer {
      state = TeamsState.otherKeysOnServer;
    } on OtherAccountOnServer {
      state = TeamsState.otherAccountOnServer;
    } on SyncFailure catch (e) {
      if (e.code == 'teams_disabled') {
        state = TeamsState.off;
      } else if (e.missingOnServer) {
        state = TeamsState.unavailable;
      } else {
        rethrow;
      }
    } finally {
      _exchanging = false;
      if (_isOpen) notifyListeners();
    }
  });

  static const _attempts = 4;

  Future<void> _exchangeWith(SyncServer server, SyncAccount signIn) async {
    if (_teams.isNotEmpty || vault.joinedTeams.isNotEmpty) await _publishKeys(server, signIn);
    for (var attempt = 1; attempt <= _attempts; attempt++) {
      _refreshed.clear();
      final overview = await _answer(signIn, server.teams(signIn.token));
      state = TeamsState.on;
      received = overview.received;
      sent = overview.sent;
      try {
        await _takeOverview(server, signIn, overview, last: attempt == _attempts);
        return;
      } on _Outdated {
        continue;
      }
    }
  }

  Future<T> _answer<T>(SyncAccount signIn, Future<T> request) async {
    final answer = await request;
    if (!_isOpen || _turnsUnlock != _unlock || !signIn.isSameSignIn(vault.account)) throw StateError('another sign-in');
    return answer;
  }

  Future<TeamMember> _publishKeys(SyncServer server, SyncAccount signIn) async {
    final known = _member;
    if (known != null) return known;
    final member = await _answer(signIn, TeamMember.publish(server, signIn.token, vault.memberKeys));
    if (_account != null && _account != member.account) throw const OtherAccountOnServer();
    _account = member.account;
    return _member = member;
  }

  Future<void> _takeOverview(
    SyncServer server,
    SyncAccount signIn,
    api.TeamsOverview overview, {
    required bool last,
  }) async {
    final account = _account;
    if (account == null) return;
    if (!_isSaved) await _save();
    final left = [
      for (final id in _teams.keys)
        if (_joinedAs(account, id).isEmpty) id,
    ];
    for (final id in left) {
      await _removeTeam(id);
    }
    unopened.clear();
    final servedIds = <String>{};
    for (final summary in overview.teams) {
      final joined = _joinedAs(account, summary.teamId);
      if (joined.isEmpty) continue;
      servedIds.add(summary.teamId);
      await _takeTeam(server, signIn, summary, joined, overview.restoreNumber, last: last);
    }
    for (final team in teams) {
      if (!servedIds.contains(team.id)) {
        team
          ..problem = TeamProblem.notOnServer
          ..served = null;
      }
    }
    await _rememberContacts();
  }

  Future<void> _takeTeam(
    SyncServer server,
    SyncAccount signIn,
    api.TeamSummary summary,
    List<JoinedTeamEntry> joined,
    String restoreNumber, {
    required bool last,
  }) async {
    final id = summary.teamId, known = _teams[id];
    void stop(TeamProblem problem) {
      if (known == null) {
        unopened[id] = problem;
      } else {
        known.problem = problem;
      }
    }

    if (known != null && known.restoreNumber != restoreNumber) {
      if (known.isOver && summary.number == known.team.number && summary.head == known.team.head) {
        known.restoreNumber = restoreNumber;
        return _save();
      }
      _member = null;
      return stop(TeamProblem.serverWentBack);
    }
    final TeamLog log;
    try {
      log = await _newestLog(server, signIn, summary, known?.log);
      _checkList(log.team, id, joined);
    } on ServerWentBack {
      return stop(TeamProblem.serverWentBack);
    } on TeamNeedsNewerApp {
      return stop(TeamProblem.needsNewerApp);
    } on BrokenTeamList {
      return stop(TeamProblem.brokenList);
    } on _ListProblem catch (e) {
      return stop(e.problem);
    }
    final team = known ?? SharedTeam(log, account: _account!, restoreNumber: restoreNumber);
    _teams[id] = team;
    team
      ..problem = null
      ..served = summary;
    if (known == null || log.team.number != known.log.team.number) await _follow(team, log);
    for (final id in team.vaults.keys) {
      if (team.roleIn(id) == null) team.vaultProblems[id] = SharedVaultProblem.notOnServer;
    }
    if (team.isOver) return;
    if (log.team.number != summary.number) throw const _Outdated();
    await _exchangeVaults(server, signIn, team, summary, last: last);
  }

  Future<TeamLog> _newestLog(SyncServer server, SyncAccount signIn, api.TeamSummary summary, TeamLog? known) async {
    Future<List<SignedTeamEvent>> events({int after = 0}) =>
        _answer(signIn, server.teamEvents(signIn.token, summary.teamId, after: after));
    if (known == null) return TeamLog.replay(_crypto, await events());
    final team = known.team;
    if (summary.number == team.number && summary.head == team.head) return known;
    if (summary.number > team.number) {
      try {
        return known.followedBy(await events(after: team.number));
      } on BrokenTeamList {
        return known.continuedBy(await events());
      }
    }
    return known.continuedBy(await events());
  }

  void _checkList(Team team, String id, List<JoinedTeamEntry> joined) {
    if (team.id != id) throw const BrokenTeamList('another team');
    for (final contact in vault.teamContacts) {
      final keys = team.knownKeys[contact.account];
      if (contact.ownAccount == _account && keys != null && keys != contact.keys) {
        throw const _ListProblem(TeamProblem.otherKeysOfMember);
      }
    }
    final adder = team.addedBy[_account];
    final addedByInviter = joined.any((entry) => entry.addedBy == adder?.account && entry.addedByKeys == adder?.keys);
    if (!addedByInviter || team.knownKeys[_account] != vault.memberKeys.public) {
      throw const _ListProblem(TeamProblem.addedBySomeoneElse);
    }
  }

  Future<void> _follow(SharedTeam team, TeamLog log) async {
    final before = team.team, after = log.team, wasOver = team.isOver;
    team.follow(log);
    final everything = wasOver
        ? null
        : after.deleted
        ? EndOfAccess.teamDeleted
        : after.members.containsKey(team.account)
        ? null
        : EndOfAccess.takenOffTeam;
    team.vaultProblems.removeWhere((id, _) => !team.vaults.containsKey(id) && team.roleIn(id) == null);
    final waiting = team.vaults.values.fold(0, (sum, shared) => sum + shared.waitingChanges);
    for (final MapEntry(key: id, value: shared) in [...team.vaults.entries]) {
      if (everything == null) {
        final wasInIt = before.vaults[id]?.access.containsKey(team.account) ?? false;
        if (!wasInIt || team.roleIn(id) != null) continue;
        _ended.add((
          why: after.vaults.containsKey(id) ? EndOfAccess.takenOffVault : EndOfAccess.vaultDeleted,
          team: after.name,
          vault: shared.name,
          droppedChanges: shared.waitingChanges,
        ));
      }
      await _removeVault(team, id);
    }
    if (everything != null) {
      _ended.add((why: everything, team: after.name, vault: null, droppedChanges: waiting));
    }
    for (final MapEntry(key: id, value: shared) in team.vaults.entries) {
      shared.role = team.roleOfCopy(id);
    }
    await _save();
  }

  Future<void> _removeVault(SharedTeam team, String id) async {
    final shared = team.vaults.remove(id);
    team.vaultProblems.remove(id);
    team.toCompareAfterRestore.remove(id);
    team.removedPeopleWithKey.remove(id);
    if (shared == null) return;
    shared.removeListener(_onSharedVault);
    await shared.deleteFromDevice();
  }

  Future<void> _removeTeam(String id) async {
    final team = _teams[id];
    if (team == null) return;
    for (final vault in [...team.vaults.keys]) {
      await _removeVault(team, vault);
    }
    _teams.remove(id);
    await _save();
  }

  Future<void> _exchangeVaults(
    SyncServer server,
    SyncAccount signIn,
    SharedTeam team,
    api.TeamSummary summary, {
    required bool last,
  }) async {
    final cursors = {for (final cursor in summary.vaults) cursor.vaultId: cursor};
    for (final MapEntry(key: id, value: state) in team.team.vaults.entries) {
      if (team.roleIn(id) == null) continue;
      final cursor = cursors[id];
      if (cursor == null) {
        team.vaultProblems[id] = SharedVaultProblem.notOnServer;
        continue;
      }
      if (_teams.values.any((other) => other != team && other.vaults.containsKey(id))) {
        team.vaultProblems[id] = SharedVaultProblem.otherKey;
        continue;
      }
      if (cursor.generation != state.generation) throw const _Outdated();
      try {
        await _exchangeVault(server, signIn, team, state, cursor, last: last);
      } on SyncFailure catch (e) {
        if (e.code == 'shared_vault_changed' || e.code == 'shared_vault_not_found') throw const _Outdated();
        rethrow;
      }
    }
  }

  Future<void> _exchangeVault(
    SyncServer server,
    SyncAccount signIn,
    SharedTeam team,
    SharedVaultState state,
    api.SharedVaultCursor cursor, {
    required bool last,
  }) async {
    final id = cursor.vaultId, sealedKey = base64.decode(cursor.sealedKey);
    var shared = team.vaults[id];
    if (!_isOpen) throw StateError('the vault was locked');
    if (shared == null) {
      final fresh = SharedVault.create(
        file: await _store.fileOf(id),
        personal: vault,
        place: (team: team.id, vault: id, generation: state.generation),
        account: team.account,
        sealedKey: sealedKey,
      );
      if (!fresh.open(check: state.check)) {
        team.vaultProblems[id] = SharedVaultProblem.otherKey;
        return;
      }
      shared = team.vaults[id] = fresh..role = state.access[team.account]!;
      _attach(shared);
    }
    if (shared.status != VaultStatus.unlocked) {
      team.vaultProblems[id] = SharedVaultProblem.otherKey;
      return;
    }
    final afterRestore = team.toCompareAfterRestore.contains(id);
    if (shared.generation != state.generation || afterRestore) {
      final all = await _pullWhole(server, signIn, team, state, id, last: last);
      final taken = await shared.takeGeneration(
        generation: state.generation,
        sealedKey: sealedKey,
        check: state.check,
        records: all.records,
        cursor: all.revision,
        afterRestore: afterRestore,
      );
      if (!taken) {
        team.vaultProblems[id] = SharedVaultProblem.otherKey;
        return;
      }
      await shared.noteRefused(all.refused);
      if (team.toCompareAfterRestore.remove(id)) await _save();
    } else if (shared.cursor == 0 || cursor.revision < shared.cursor) {
      final all = await _pullWhole(server, signIn, team, state, id, last: last);
      final (:records, :refused) = _checked(team, state, all.records, shared, last: last);
      await shared.applyPulled(records, all.revision, everything: true);
      await shared.noteRefused([...all.refused, ...refused]);
    } else {
      while (shared.cursor < cursor.revision) {
        final page = await _answer(signIn, server.pullShared(signIn.token, id, shared.cursor));
        if (page.generation != state.generation) throw const _Outdated();
        final (:records, :refused) = _checked(team, state, page.records, shared, last: last);
        await shared.applyPulled(records, page.revision);
        await shared.noteRefused(refused);
        if (!page.more) break;
      }
    }
    team.vaultProblems.remove(id);
    if (await _send(server, signIn, team, state, shared, last: last)) _refreshed.add(id);
  }

  ({List<StoredRecord> records, List<String> refused}) _checked(
    SharedTeam team,
    SharedVaultState state,
    List<StoredRecord> fromServer,
    SharedVault shared, {
    required bool last,
  }) {
    final records = <StoredRecord>[], refused = <String>[];
    for (final record in fromServer) {
      if (shared.accepts(record, _authorKeys(team, state, record))) {
        records.add(record);
      } else {
        refused.add(record.id);
      }
    }
    if (refused.isNotEmpty && !last) throw const _Outdated();
    return (records: records, refused: refused);
  }

  static PublicMemberKeys? _authorKeys(SharedTeam team, SharedVaultState state, StoredRecord record) =>
      switch (state.access[record.author]) {
        TeamRole.editor || TeamRole.manager => team.team.members[record.author],
        _ => null,
      };

  Future<({List<StoredRecord> records, List<String> refused, int revision})> _pullWhole(
    SyncServer server,
    SyncAccount signIn,
    SharedTeam team,
    SharedVaultState state,
    String id, {
    required bool last,
  }) async {
    final all = <String, StoredRecord>{};
    var cursor = 0, more = true;
    while (more) {
      final page = await _answer(signIn, server.pullShared(signIn.token, id, cursor));
      if (page.generation != state.generation) throw const _Outdated();
      for (final record in page.records) {
        all[record.id] = record;
      }
      cursor = page.revision;
      more = page.more;
    }
    final place = (team: team.id, vault: id, generation: state.generation);
    final records = <StoredRecord>[], refused = <String>[];
    for (final record in all.values) {
      final keys = _authorKeys(team, state, record);
      if (keys != null && SharedVault.signatureHolds(_crypto, place, record, keys)) {
        records.add(record);
      } else {
        refused.add(record.id);
      }
    }
    if (refused.isNotEmpty && !last) throw const _Outdated();
    return (records: records, refused: refused, revision: cursor);
  }

  bool waitsForOthers(SharedTeam team, String vault) =>
      team.noticesIn(vault).any((notice) => notice.accountId == team.account) ||
      team.removedPeopleWithKeyOf(vault).isNotEmpty;

  static const _pushRounds = 3;

  Future<bool> _send(
    SyncServer server,
    SyncAccount signIn,
    SharedTeam team,
    SharedVaultState state,
    SharedVault shared, {
    required bool last,
  }) async {
    if (!shared.takesChanges || waitsForOthers(team, shared.vaultId)) return true;
    for (var round = 0; round < _pushRounds; round++) {
      final waiting = [
        for (final record in shared.dirtyRecords)
          if (!record.behind) record,
      ];
      if (waiting.isEmpty) return true;
      for (final chunk in SyncEngine.pushChunks(waiting)) {
        final unchanged = shared.sending(chunk);
        if (unchanged.isEmpty) continue;
        final PushResult result;
        try {
          result = await _answer(signIn, server.pushShared(signIn.token, shared.vaultId, shared.generation, unchanged));
        } on SyncFailure catch (e) {
          if (e.code == 'shared_vault_full') {
            team.vaultProblems[shared.vaultId] = SharedVaultProblem.full;
            return false;
          }
          if (e.code == 'team_role_required') return last ? false : throw const _Outdated();
          rethrow;
        }
        final (:records, :refused) = _checked(
          team,
          state,
          [for (final (_, current) in result.conflicts) ?current],
          shared,
          last: last,
        );
        final accepted = {for (final record in records) record.id: record};
        await shared.applyPushed(
          accepted: result.accepted,
          conflicts: [
            for (final (id, current) in result.conflicts)
              if (current == null || accepted.containsKey(id)) (id, current),
          ],
        );
        await shared.noteRefused(refused);
      }
    }
    return true;
  }

  Future<void> _rememberContacts() async {
    final known = {
      for (final entry in vault.teamContacts)
        if (entry.ownAccount == _account) entry.account,
    };
    final met = <TeamContactEntry>[];
    for (final team in teams) {
      for (final MapEntry(key: account, value: keys) in team.team.members.entries) {
        if (account == _account || !known.add(account)) continue;
        met.add(_contactEntry(account, team.person(account)?.email ?? '', keys, compared: false));
      }
    }
    if (met.isNotEmpty) await vault.putAll(met);
  }

  TeamContactEntry _contactEntry(String account, String address, PublicMemberKeys keys, {required bool compared}) =>
      TeamContactEntry(
        id: vault.newId(),
        ownAccount: _account!,
        account: account,
        address: address,
        keys: keys,
        compared: compared,
      );

  Future<void> forgetEnded() async {
    _ended.clear();
    notifyListeners();
    await _inTurn(_save);
  }

  @override
  void dispose() {
    engine.afterOwnVault = null;
    vault
      ..refreshNow = null
      ..beforeForgettingKey = null
      ..onOtherAccount = null
      ..removeListener(_onVault);
    super.dispose();
  }
}

class OtherAccountOnServer implements Exception {
  const OtherAccountOnServer();
}

class _ListProblem implements Exception {
  const _ListProblem(this.problem);

  final TeamProblem problem;
}
