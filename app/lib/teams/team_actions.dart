part of 'teams.dart';

enum TeamStop { notSignedIn, notStored, otherKeysOfMember, teamStopped, vaultNotOpen, changedMeanwhile }

class TeamActionStopped implements Exception {
  const TeamActionStopped(this.why);

  final TeamStop why;

  @override
  String toString() => 'TeamActionStopped(${why.name})';
}

typedef AcceptedLosses = Map<String, int>;

class EntriesWouldBeLeftOut implements Exception {
  const EntriesWouldBeLeftOut(this.vaultId, this.vault, this.count);

  final String vaultId;
  final SharedVault? vault;
  final int count;
}

class RestoredTeam {
  const RestoredTeam._(this._log, this._restoreNumber, this.commonEvents, this.accessAgain, this.ownersAgain);

  final TeamLog _log;
  final String _restoreNumber;
  final int commonEvents;
  final Map<String, Set<String>> accessAgain;
  final Set<String> ownersAgain;
}

extension TeamActions on Teams {
  Future<T> _act<T>(Future<T> Function(SyncServer server, SyncAccount signIn) step) => _inTurn(() async {
    final signIn = vault.account;
    if (!_isOpen || signIn == null) throw const TeamActionStopped(TeamStop.notSignedIn);
    _exchanging = true;
    try {
      await _load();
      return await step(engine.serverFor(signIn.server), signIn);
    } finally {
      _exchanging = false;
      _changed();
    }
  });

  SharedTeam _running(String teamId) {
    final team = _teams[teamId];
    if (team == null || team.problem != null || team.isOver) throw const TeamActionStopped(TeamStop.teamStopped);
    return team;
  }

  SharedVault _openIn(SharedTeam team, String vaultId) {
    final shared = team.vaults[vaultId];
    if (shared == null ||
        shared.status != VaultStatus.unlocked ||
        shared.generation != team.team.vaults[vaultId]?.generation ||
        team.toCompareAfterRestore.contains(vaultId)) {
      throw const TeamActionStopped(TeamStop.vaultNotOpen);
    }
    return shared;
  }

  Future<TeamMember> _ownKeysPublished() => _act(_publishKeys);

  Future<void> _storeFirst(List<EntryOfOneAccount> entries) async {
    if (entries.isEmpty) return;
    final before = {for (final entry in entries) entry.id: vault.entry<EntryOfOneAccount>(entry.id)};
    await vault.putAll(entries);
    await engine.sync();
    if (!entries.any((entry) => vault.isWaiting(entry.id))) return;
    await vault.putAll(
      before.values.nonNulls,
      deleting: [
        for (final MapEntry(key: id, value: entry) in before.entries)
          if (entry == null) id,
      ],
    );
    throw const TeamActionStopped(TeamStop.notStored);
  }

  Future<String> createTeam(String name) async {
    final me = await _ownKeysPublished();
    final log = TeamLog.create(_crypto, name: name, account: me.account, keys: vault.memberKeys);
    final joined = JoinedTeamEntry(
      id: vault.newId(),
      ownAccount: me.account,
      team: log.team.id,
      addedBy: me.account,
      addedByKeys: me.keys.public,
    );
    await _storeFirst([joined]);
    try {
      await _act((server, signIn) => _answer(signIn, server.createTeam(signIn.token, log.events.single)));
    } on SyncFailure catch (e) {
      if (!e.unreachable) await vault.delete(joined.id);
      rethrow;
    }
    await engine.sync();
    return log.team.id;
  }

  List<TeamContactEntry> _contactAs(String account, String address, PublicMemberKeys keys, {required bool compared}) {
    if (_isKnownWithOtherKeys(account, keys)) throw const TeamActionStopped(TeamStop.otherKeysOfMember);
    final known = vault.teamContacts.where((entry) => entry.ownAccount == _account && entry.account == account);
    if (!compared) return [if (known.isEmpty) _contactEntry(account, address, keys, compared: false)];
    return [
      if (known.isEmpty) _contactEntry(account, address, keys, compared: true),
      for (final entry in known)
        entry.changedBy({'compared': true, if (address.isNotEmpty) 'address': address}) as TeamContactEntry,
      if (address.isNotEmpty)
        for (final entry in vault.teamContacts)
          if (entry.ownAccount == _account && entry.account != account && entry.address == address)
            entry.changedBy({'address': '', 'compared': false}) as TeamContactEntry,
    ];
  }

  Future<void> noteCompared(String account, String address, PublicMemberKeys keys) =>
      vault.putAll(_contactAs(account, address, keys, compared: true));

  Future<void> accept(api.ReceivedInvitation invitation, {required bool compared}) async {
    final me = await _ownKeysPublished();
    final inviter = invitation.invitedBy;
    final keys = (signing: inviter.signingKey, receiving: inviter.receivingKey);
    final contact = _contactAs(inviter.accountId, inviter.email, keys, compared: compared);
    final isRecorded = _joinedAs(
      me.account,
      invitation.teamId,
    ).any((entry) => entry.addedBy == inviter.accountId && entry.addedByKeys == keys);
    await _storeFirst([
      ...contact,
      if (!isRecorded)
        JoinedTeamEntry(
          id: vault.newId(),
          ownAccount: me.account,
          team: invitation.teamId,
          addedBy: inviter.accountId,
          addedByKeys: keys,
        ),
    ]);
    await _act((server, signIn) => _answer(signIn, server.acceptTeamInvitation(signIn.token, invitation.id)));
    await engine.sync();
  }

  Future<void> invite(String teamId, String email) => _act((server, signIn) async {
    await _publishKeys(server, signIn);
    await _answer(signIn, server.inviteToTeam(signIn.token, teamId, email));
    await _exchangeWith(server, signIn);
  });

  Future<void> _commit(
    SyncServer server,
    SyncAccount signIn,
    String teamId,
    TeamChange? Function(SharedTeam team) next, {
    Map<String, Uint8List> Function(SharedTeam team)? sealedKeys,
  }) => _untilUnchanged(server, signIn, () async {
    final team = _running(teamId), change = next(team);
    if (change == null) return;
    final log = team.log.withChange(change, account: team.account, keys: vault.memberKeys);
    final keys = sealedKeys?.call(team) ?? const {};
    await _answer(signIn, server.changeTeam(signIn.token, teamId, log.events.last, sealedKeys: keys));
    await _follow(team, log);
  });

  Future<void> _untilUnchanged(SyncServer server, SyncAccount signIn, Future<void> Function() step) async {
    for (var attempt = 1; attempt <= Teams._attempts; attempt++) {
      try {
        return await step();
      } on SyncFailure catch (e) {
        if (e.code != 'team_changed' && e.code != 'shared_vault_changed') rethrow;
        await _exchangeWith(server, signIn);
      } on _Outdated {
        await _exchangeWith(server, signIn);
      }
    }
    throw const TeamActionStopped(TeamStop.changedMeanwhile);
  }

  Future<void> _change(String teamId, TeamChange? Function(SharedTeam team) next) => _act((server, signIn) async {
    await _commit(server, signIn, teamId, next);
    await _exchangeWith(server, signIn);
  });

  Future<void> renameTeam(String teamId, String name) =>
      _change(teamId, (team) => team.team.name == name ? null : RenameTeam(name));

  Future<void> deleteTeam(String teamId) => _change(teamId, (_) => const DeleteTeam());

  Future<String> createSharedVault(String teamId, String name, {Map<String, TeamRole> roles = const {}}) =>
      _act((server, signIn) async {
        final id = VaultCrypto.newId(), key = _crypto.newSharedKey();
        try {
          Map<String, TeamRole> access(SharedTeam team) => {
            for (final MapEntry(key: account, value: role) in roles.entries)
              if (team.team.members.containsKey(account)) account: role,
            for (final owner in team.team.owners) owner: TeamRole.manager,
          };
          final check = _crypto.sharedKeyCheck(key, team: teamId, vault: id);
          await _commit(
            server,
            signIn,
            teamId,
            (team) => CreateVault(id, SharedVaultState(generation: 1, check: check, access: access(team))),
            sealedKeys: (team) => _sealedToAll(key, team, access(team).keys),
          );
          await _exchangeWith(server, signIn);
          await _openIn(_running(teamId), id).put(SharedVaultNameEntry(name));
          await _exchangeWith(server, signIn);
          return id;
        } finally {
          key.dispose();
        }
      });

  Map<String, Uint8List> _sealedToAll(SecureKey key, SharedTeam team, Iterable<String> accounts) => {
    for (final account in accounts) account: _crypto.sealSharedKey(key, team.team.members[account]!),
  };

  Future<void> deleteSharedVault(String teamId, String vaultId) =>
      _change(teamId, (team) => team.team.vaults.containsKey(vaultId) ? DeleteVault(vaultId) : null);

  Future<void> _giveRole(
    SyncServer server,
    SyncAccount signIn,
    String teamId,
    String vaultId,
    String account,
    TeamRole role, {
    bool onlyWithoutOne = false,
  }) => _commit(
    server,
    signIn,
    teamId,
    (team) {
      final state = team.team.vaults[vaultId];
      final now = state?.access[account];
      if (state == null || now == role || onlyWithoutOne && now != null) return null;
      return SetVault(
        vaultId,
        SharedVaultState(generation: state.generation, check: state.check, access: {...state.access, account: role}),
      );
    },
    sealedKeys: (team) => team.team.vaults[vaultId]!.access.containsKey(account)
        ? const {}
        : {account: _openIn(team, vaultId).sealKeyTo(team.team.members[account]!)},
  );

  Future<void> addMember(
    api.SentInvitation invitation, {
    required Map<String, TeamRole> roles,
    required bool compared,
  }) => _act((server, signIn) async {
    final accepted = invitation.acceptedBy!, account = accepted.accountId;
    final keys = (signing: accepted.signingKey, receiving: accepted.receivingKey);
    await vault.putAll(_contactAs(account, invitation.email, keys, compared: compared));
    _running(invitation.teamId).rolesToGive
      ..remove(account)
      ..addAll({
        if (roles.isNotEmpty) account: {...roles},
      });
    await _save();
    await _commit(
      server,
      signIn,
      invitation.teamId,
      (team) => team.team.members.containsKey(account) ? null : AddMember(account, keys),
    );
    await _giveChosenRoles(server, signIn, invitation.teamId, account);
    await _exchangeWith(server, signIn);
  });

  Future<void> giveChosenRoles(String teamId, String account) => _act((server, signIn) async {
    await _giveChosenRoles(server, signIn, teamId, account);
    await _exchangeWith(server, signIn);
  });

  Future<void> _giveChosenRoles(SyncServer server, SyncAccount signIn, String teamId, String account) async {
    final chosen = {...?_running(teamId).rolesToGive[account]};
    for (final MapEntry(key: vaultId, value: role) in chosen.entries) {
      await _giveRole(server, signIn, teamId, vaultId, account, role, onlyWithoutOne: true);
      final team = _running(teamId), rest = team.rolesToGive[account]?..remove(vaultId);
      if (rest?.isEmpty ?? false) team.rolesToGive.remove(account);
      await _save();
    }
  }

  Future<void> setRole(
    String teamId,
    String vaultId,
    String account,
    TeamRole? role, {
    AcceptedLosses losses = const {},
  }) => _act((server, signIn) async {
    if (role != null && !takesAccessAway(_running(teamId).roleIn(vaultId, account), role)) {
      await _giveRole(server, signIn, teamId, vaultId, account, role);
    } else {
      await _replaceKey(server, signIn, teamId, vaultId, {account: role}, losses);
    }
    await _exchangeWith(server, signIn);
  });

  Future<void> takeBackEndOfAccess(String teamId, String vaultId, String account) => _act((server, signIn) async {
    await _answer(signIn, server.takeBackEndOfAccess(signIn.token, teamId, vaultId, account));
    if (_running(teamId).toRemove.remove(account)) await _save();
    await _exchangeWith(server, signIn);
  });

  Future<void> replaceKey(String teamId, String vaultId, {AcceptedLosses losses = const {}}) =>
      _act((server, signIn) async {
        final ending = {
          for (final notice in _running(teamId).noticesIn(vaultId))
            notice.accountId: notice.staysAsReader ? TeamRole.reader : null,
        };
        await _replaceKey(server, signIn, teamId, vaultId, ending, losses);
        await _exchangeWith(server, signIn);
      });

  Future<void> _announce(
    SyncServer server,
    SyncAccount signIn,
    String teamId,
    String vaultId,
    Map<String, TeamRole?> losing,
  ) async {
    final team = _running(teamId);
    for (final MapEntry(key: account, value: role) in losing.entries) {
      if (team.team.owners.contains(account) || !takesAccessAway(team.roleIn(vaultId, account), role)) continue;
      await _answer(
        signIn,
        server.announceEndOfAccess(signIn.token, teamId, vaultId, account, staysAsReader: role == TeamRole.reader),
      );
    }
  }

  Future<void> _replaceKey(
    SyncServer server,
    SyncAccount signIn,
    String teamId,
    String vaultId,
    Map<String, TeamRole?> losing,
    AcceptedLosses losses,
  ) async {
    await _announce(server, signIn, teamId, vaultId, losing);
    final key = _crypto.newSharedKey();
    try {
      await _untilUnchanged(server, signIn, () async {
        final team = _running(teamId), state = team.team.vaults[vaultId];
        if (state == null) return;
        if (losing.isNotEmpty && !losing.entries.any((one) => takesAccessAway(state.access[one.key], one.value))) {
          return;
        }
        final shared = team.vaultProblems[vaultId] == SharedVaultProblem.otherKey ? null : _openIn(team, vaultId);
        final all = await _pullWhole(server, signIn, team, state, vaultId, last: true);
        final readable = shared == null ? const <StoredRecord>[] : all.records.where(shared.reads).toList();
        final leftOut = all.refused.length + all.records.length - readable.length;
        if (leftOut > (losses[vaultId] ?? 0)) throw EntriesWouldBeLeftOut(vaultId, team.vaults[vaultId], leftOut);
        final access = {
          for (final MapEntry(key: account, value: role) in state.access.entries)
            if (!losing.containsKey(account)) account: role else account: ?losing[account],
        };
        final check = _crypto.sharedKeyCheck(key, team: teamId, vault: vaultId);
        final log = team.log.withChange(
          SetVault(vaultId, SharedVaultState(generation: state.generation + 1, check: check, access: access)),
          account: team.account,
          keys: vault.memberKeys,
        );
        await _answer(
          signIn,
          server.replaceSharedKey(
            signIn.token,
            vaultId,
            log.events.last,
            sealedKeys: _sealedToAll(key, team, access.keys),
            revision: all.revision,
            records: shared?.resealed(readable, key) ?? const [],
          ),
        );
        await _follow(team, log);
      });
    } finally {
      key.dispose();
    }
  }

  Future<void> removeMember(
    String teamId,
    String account, {
    AcceptedLosses losses = const {},
    void Function(String vaultId)? beforeNewKeyOf,
  }) => _act((server, signIn) async {
    if (_running(teamId).rolesToGive.remove(account) != null) await _save();
    await _commit(server, signIn, teamId, (team) => team.team.owners.contains(account) ? RemoveOwner(account) : null);
    List<String> vaultsOf() => [
      for (final MapEntry(key: id, value: state) in _running(teamId).team.vaults.entries)
        if (state.access.containsKey(account)) id,
    ];
    for (final vaultId in vaultsOf()) {
      await _announce(server, signIn, teamId, vaultId, {account: null});
      if (_running(teamId).toRemove.add(account)) await _save();
    }
    for (final vaultId in vaultsOf()) {
      beforeNewKeyOf?.call(vaultId);
      await _replaceKey(server, signIn, teamId, vaultId, {account: null}, losses);
      await _exchangeWith(server, signIn);
    }
    await _commit(
      server,
      signIn,
      teamId,
      (team) => team.team.members.containsKey(account) ? RemoveMember(account) : null,
    );
    await _exchangeWith(server, signIn);
  });

  Future<void> makeOwner(String teamId, String account) => _act((server, signIn) async {
    for (final vaultId in [..._running(teamId).team.vaults.keys]) {
      await _giveRole(server, signIn, teamId, vaultId, account, TeamRole.manager);
    }
    await _commit(server, signIn, teamId, (team) => team.team.owners.contains(account) ? null : AddOwner(account));
    await _exchangeWith(server, signIn);
  });

  Future<void> endOwnership(String teamId, String account) =>
      _change(teamId, (team) => team.team.owners.contains(account) ? RemoveOwner(account) : null);

  Future<void> leave(String teamId) => _act((server, signIn) async {
    final account = _running(teamId).account;
    await _commit(server, signIn, teamId, (team) => team.isOwner ? RemoveOwner(account) : null);
    await _answer(signIn, server.leaveTeam(signIn.token, teamId));
    await _forgetTeam(teamId);
  });

  Future<void> removeFromDevice(String teamId) => _inTurn(() async {
    if (_teams[teamId]?.problem == TeamProblem.notOnServer) await _forgetTeam(teamId);
    _changed();
  });

  Future<void> removeCopiesOfOtherAccount() async {
    await _inTurn(() async {
      if (state != TeamsState.otherAccountOnServer) return;
      await _deleteCopies();
      await _load();
    });
    await engine.sync();
  }

  Future<void> removeVaultFromDevice(String teamId, String vaultId) => _inTurn(() async {
    final team = _teams[teamId];
    if (team != null && team.roleIn(vaultId) == null) await _removeVault(team, vaultId);
    _changed();
  });

  Future<void> _forgetTeam(String teamId) async {
    await vault.putAll(const [], deleting: [for (final entry in _joinedAs(_account!, teamId)) entry.id]);
    await _removeTeam(teamId);
  }

  Future<RestoredTeam?> readRestoredTeam(String teamId) => _act((server, signIn) async {
    await _publishKeys(server, signIn);
    final overview = await _answer(signIn, server.teams(signIn.token));
    if (!overview.teams.any((team) => team.teamId == teamId)) return null;
    final log = TeamLog.replay(_crypto, await _answer(signIn, server.teamEvents(signIn.token, teamId)));
    _checkList(log.team, teamId, _joinedAs(_account!, teamId));
    final own = _teams[teamId]!.log, before = own.team;
    var common = 0;
    while (common < own.events.length && common < log.events.length && own.events[common].sameAs(log.events[common])) {
      common++;
    }
    return RestoredTeam._(log, overview.restoreNumber, common, {
      for (final account in log.team.members.keys)
        if (_moreAccessIn(log.team, before, account) case final again
            when again.isNotEmpty || before.deleted || !before.members.containsKey(account))
          account: again,
    }, before.deleted ? log.team.owners : log.team.owners.difference(before.owners));
  });

  static Set<String> _moreAccessIn(Team server, Team own, String account) => {
    for (final MapEntry(key: id, value: state) in server.vaults.entries)
      if (_rank(state.access[account]) > _rank(own.deleted ? null : own.vaults[id]?.access[account])) id,
  };

  static int _rank(TeamRole? role) => role == null ? -1 : role.index;

  Future<void> goOnAfterRestore(String teamId, RestoredTeam restored) => _act((server, signIn) async {
    final team = _teams[teamId]!..goOnFrom(restored._log, restored._restoreNumber);
    for (final MapEntry(key: id, value: shared) in team.vaults.entries) {
      shared.role = team.roleOfCopy(id);
    }
    await _save();
    await _exchangeWith(server, signIn);
  });

  Future<void> letStay(String teamId, String vaultId, Set<String> accounts) => _act((server, signIn) async {
    _running(teamId).letStay(vaultId, accounts);
    await _save();
    await _exchangeWith(server, signIn);
  });
}
