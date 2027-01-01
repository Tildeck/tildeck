import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:tildeck/teams/team_crypto.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/team_log.dart';
import 'package:tildeck/vault/vault_crypto.dart';

typedef Json = Map<String, dynamic>;

class FakeAccount {
  FakeAccount(this.id, this.email);

  final String id;
  final String email;
  Json? keys;
  String state = 'active';

  FakeAccount renamed(String email) => FakeAccount(id, email)..keys = keys;
}

class FakeSharedVault {
  int revision = 0;
  final records = <String, Json>{};
  final sealedKeys = <String, String>{};
}

class FakeTeam {
  FakeTeam(this.log);

  TeamLog log;
  final members = <String, int?>{};
  final left = <String>{};
  final vaults = <String, FakeSharedVault>{};
  final notices = <Json>[];
}

class FakeTeamServer {
  FakeTeamServer(this.crypto);

  final TeamCrypto crypto;
  final accounts = <String, FakeAccount>{};
  final teams = <String, FakeTeam>{};
  final invitations = <Json>[];
  String restoreNumber = 'first';
  bool on = true;

  final calls = <String>[];
  final losesAnswersOf = <String>{};
  final refusesPushesTo = <String, ({int status, String code})>{};
  void Function(String call)? before;
  Json Function(Json record)? servesInstead;

  static const longestPage = 2;

  static http.Response _error(int status, String code) =>
      http.Response(jsonEncode({'error': code}), status, headers: {'content-type': 'application/json'});

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

  static final _done = http.Response('', 204);

  http.Response? answer(String accountId, http.Request request, Json body) {
    final path = request.url.path;
    if (!path.startsWith('/api/teams') && !path.startsWith('/api/sync/vaults/')) return null;
    if (!on) return _error(403, 'teams_disabled');
    final parts = path.split('/').skip(2).toList();
    final call = '${request.method} ${_callOf(parts)}';
    calls.add(call);
    before?.call(call);
    final account = accounts[accountId]!;
    final result = parts.first == 'sync'
        ? _vault(account, parts[2], request, body)
        : _teamsCall(account, call, parts, request, body);
    if (losesAnswersOf.remove(call)) throw http.ClientException('the answer was lost');
    return result;
  }

  static String _callOf(List<String> parts) => switch (parts) {
    ['sync', 'vaults', _, final what] => 'vault $what',
    ['teams', 'invitations', _, final what] => what,
    ['teams', 'keys'] => 'keys',
    ['teams'] => 'teams',
    ['teams', _] => 'events',
    ['teams', _, 'vaults', _, 'notices', _] => 'notice',
    ['teams', _, final what] => what,
    _ => parts.join('/'),
  };

  http.Response _teamsCall(FakeAccount account, String call, List<String> parts, http.Request request, Json body) {
    String teamId() => '${parts[1].replaceAll('-', '+').replaceAll('_', '/')}=';
    switch (call) {
      case 'PUT keys':
        return _json({'account_id': account.id, ...account.keys ??= body});
      case 'GET teams':
        return _json({
          'restore_number': restoreNumber,
          'teams': [for (final MapEntry(:key, :value) in teams.entries) ?_summary(account, key, value)],
          'received': [for (final one in invitations) ?_received(account, one)],
          'sent': [
            for (final one in invitations)
              if (one['by'] == account.id && one['closed'] != true) _sent(one),
          ],
        });
      case 'POST teams':
        final log = TeamLog.replay(crypto, [_event(body)]);
        if (teams.containsKey(log.team.id)) return _done;
        if (!_keysMatch(account, log.team.members[account.id]!)) return _error(422, 'team_event_refused');
        teams[log.team.id] = FakeTeam(log)..members[account.id] = null;
        return _done;
      case 'POST accept':
        final one = invitations.where((one) => one['id'] == parts[2] && one['closed'] != true).firstOrNull;
        if (one == null || one['email'] != account.email) return _error(404, 'team_invitation_not_found');
        one['accepted_by'] = account.id;
        return _done;
    }
    final team = teams[teamId()];
    if (team == null || !team.members.containsKey(account.id) || team.left.contains(account.id)) {
      return _error(404, 'team_not_found');
    }
    switch (call) {
      case 'GET events':
        final after = int.parse(request.url.queryParameters['after'] ?? '0');
        final number = team.members[account.id] ?? team.log.team.number;
        return _json({
          'number': number,
          'events': [
            for (final event in team.log.events.take(number).skip(after).take(longestPage))
              {'event': base64.encode(event.bytes), 'signature': base64.encode(event.signature)},
          ],
        });
      case 'POST events':
        return _changeTeam(account, team, body);
      case 'POST invitations':
        if (team.log.team.members.keys.any((id) => accounts[id]!.email == body['email'])) {
          return _error(409, 'team_member_exists');
        }
        final one = <String, dynamic>{
          'id': VaultCrypto.newId(),
          'team': teamId(),
          'email': body['email'],
          'by': account.id,
        };
        invitations.add(one);
        return _json(_sent(one), 201);
      case 'POST leave':
        if (team.log.team.owners.contains(account.id)) return _error(409, 'team_owner_cannot_leave');
        team.left.add(account.id);
        return _done;
      case 'PUT notice' || 'DELETE notice':
        team.notices.removeWhere((notice) => notice['vault_id'] == parts[3] && notice['account_id'] == parts[5]);
        if (call == 'PUT notice') {
          team.notices.add({
            'vault_id': parts[3],
            'account_id': parts[5],
            'given_by': account.id,
            'stays_as_reader': body['stays_as_reader'],
          });
        }
        return _done;
    }
    return _error(404, 'not_found');
  }

  static bool _keysMatch(FakeAccount account, PublicMemberKeys keys) =>
      account.keys?['signing_key'] == keys.signing && account.keys?['receiving_key'] == keys.receiving;

  static SignedTeamEvent _event(Json body) =>
      SignedTeamEvent(base64.decode(body['event'] as String), base64.decode(body['signature'] as String));

  Json? _summary(FakeAccount account, String id, FakeTeam team) {
    if (!team.members.containsKey(account.id) || team.left.contains(account.id)) return null;
    final removedBy = team.members[account.id], state = team.log.team;
    if (removedBy != null) {
      return {
        'team_id': id,
        'number': removedBy,
        'head': crypto.eventHash(team.log.events[removedBy - 1].bytes),
        'vaults': const <Object>[],
        'people': const <Object>[],
        'notices': const <Object>[],
      };
    }
    return {
      'team_id': id,
      'number': state.number,
      'head': state.head,
      'vaults': [
        for (final MapEntry(key: vaultId, value: vault) in team.vaults.entries)
          if (vault.sealedKeys[account.id] case final key?)
            {
              'vault_id': vaultId,
              'generation': state.vaults[vaultId]!.generation,
              'revision': vault.revision,
              'sealed_key': key,
            },
      ],
      'people': [
        for (final member in state.members.keys)
          {
            'account_id': member,
            'email': accounts[member]!.email,
            'state': team.left.contains(member) ? 'left' : accounts[member]!.state,
          },
      ],
      'notices': team.notices,
    };
  }

  Json? _received(FakeAccount account, Json one) {
    if (one['closed'] == true || one['email'] != account.email) return null;
    final inviter = accounts[one['by']]!;
    return {
      'id': one['id'],
      'team_id': one['team'],
      'team_name': teams[one['team']]!.log.team.name,
      'invited_by': {'account_id': inviter.id, 'email': inviter.email, ...inviter.keys!},
      'expires_at': '2027-01-03T12:00:00Z',
      'accepted': one['accepted_by'] != null,
    };
  }

  Json _sent(Json one) => {
    'id': one['id'],
    'team_id': one['team'],
    'email': one['email'],
    'expires_at': '2027-01-03T12:00:00Z',
    'accepted_by': one['accepted_by'] == null
        ? null
        : {'account_id': one['accepted_by'], ...accounts[one['accepted_by']]!.keys!},
  };

  (TeamLog?, http.Response?) _propose(FakeAccount account, FakeTeam team, Json body) {
    final event = _event(body);
    if (team.log.events.any((known) => known.sameAs(event))) return (null, _done);
    final decoded = TeamEvent.decode(event.bytes);
    if (decoded is! LaterTeamEvent || decoded.previous != team.log.team.head) {
      return (null, _error(409, 'team_changed'));
    }
    if (decoded.account != account.id) return (null, _error(422, 'team_event_refused'));
    try {
      return (team.log.followedBy([event]), null);
    } on BrokenTeamList {
      return (null, _error(422, 'team_event_refused'));
    }
  }

  bool _accessEnds(FakeTeam team, String vaultId, String account) =>
      !team.log.team.owners.contains(account) &&
      team.notices.any((notice) => notice['vault_id'] == vaultId && notice['account_id'] == account);

  http.Response _changeTeam(FakeAccount account, FakeTeam team, Json body) {
    final (next, refused) = _propose(account, team, body);
    if (next == null) return refused!;
    final sealedKeys = (body['sealed_keys'] as Json? ?? const {}).cast<String, String>();
    final change = TeamEvent.decode(next.events.last.bytes).change, before = team.log.team;
    bool missesKeys(Iterable<String> needed) =>
        !sealedKeys.keys.toSet().containsAll(needed) || sealedKeys.length != needed.length;
    switch (change) {
      case AddMember(account: final added, :final keys):
        final accepted = invitations.any(
          (one) => one['closed'] != true && one['by'] == account.id && one['accepted_by'] == added,
        );
        if (!accepted || !_keysMatch(accounts[added]!, keys)) return _error(404, 'team_invitation_not_found');
        for (final one in invitations) {
          if (one['email'] == accounts[added]!.email) one['closed'] = true;
        }
        team.members[added] = null;
        team.left.remove(added);
      case RemoveMember(account: final removed):
        team.members[removed] = next.team.number;
      case CreateVault(:final vault, :final state):
        if (missesKeys(state.access.keys)) return _error(422, 'team_event_refused');
        team.vaults[vault] = FakeSharedVault()..sealedKeys.addAll(sealedKeys);
      case SetVault(:final vault, :final state):
        final old = before.vaults[vault]!;
        if (state.generation != old.generation) return _error(422, 'team_event_refused');
        if (_accessEnds(team, vault, account.id)) return _error(403, 'team_role_required');
        if (missesKeys(state.access.keys.toSet().difference(old.access.keys.toSet()))) {
          return _error(422, 'team_event_refused');
        }
        team.vaults[vault]!.sealedKeys.addAll(sealedKeys);
      case DeleteVault(:final vault):
        team.vaults.remove(vault);
      case DeleteTeam():
        team.vaults.clear();
      default:
    }
    team.log = next;
    return _done;
  }

  bool _signatureHolds(FakeTeam team, String vaultId, int generation, FakeAccount author, Json record) =>
      crypto.recordSignatureHolds(
        team.log.team.members[author.id]!,
        (team: team.log.team.id, vault: vaultId, generation: generation),
        (
          id: record['id'] as String,
          version: record['version'] as int,
          deleted: record['deleted'] as bool,
          author: author.id,
        ),
        Sealed.fromJson(record),
        base64.decode(record['signature'] as String),
      );

  http.Response _vault(FakeAccount account, String vaultId, http.Request request, Json body) {
    final team = teams.values.where((team) => team.vaults.containsKey(vaultId)).firstOrNull;
    final vault = team?.vaults[vaultId], state = team?.log.team.vaults[vaultId];
    final role = state?.access[account.id];
    if (team == null || vault == null || role == null || team.left.contains(account.id)) {
      return _error(404, 'shared_vault_not_found');
    }
    if (request.method == 'GET') {
      final since = int.parse(request.url.queryParameters['since'] ?? '0');
      final waiting = vault.records.values.where((record) => (record['revision'] as int) > since).toList()
        ..sort((a, b) => (a['revision'] as int).compareTo(b['revision'] as int));
      final page = waiting.take(longestPage).toList(), more = waiting.length > page.length;
      return _json({
        'generation': state!.generation,
        'records': [for (final record in page) servesInstead?.call(record) ?? record],
        'revision': more ? page.last['revision'] : (vault.revision > since ? vault.revision : since),
        'more': more,
      });
    }
    if (_accessEnds(team, vaultId, account.id) || role == TeamRole.reader) return _error(403, 'team_role_required');
    if (request.method == 'PUT') return _replaceKey(account, team, vaultId, vault, body);
    if (refusesPushesTo[vaultId] case (:final status, :final code)?) return _error(status, code);
    if (body['generation'] != state!.generation) return _error(409, 'shared_vault_changed');
    final accepted = <Json>[], conflicts = <Json>[];
    for (final change in (body['changes'] as List).cast<Json>()) {
      if (!_signatureHolds(team, vaultId, state.generation, account, change)) return _error(422, 'invalid_request');
      final current = vault.records[change['id']];
      if (change['version'] != (current?['version'] as int? ?? 0) + 1) {
        conflicts.add({'id': change['id'], 'reason': 'version_conflict', 'current': current});
        continue;
      }
      vault.records[change['id'] as String] = {...change, 'author': account.id, 'revision': ++vault.revision};
      accepted.add({'id': change['id'], 'version': change['version'], 'revision': vault.revision});
    }
    return _json({'accepted': accepted, 'conflicts': conflicts, 'revision': vault.revision});
  }

  http.Response _replaceKey(FakeAccount account, FakeTeam team, String vaultId, FakeSharedVault vault, Json body) {
    final (next, refused) = _propose(account, team, body);
    if (next == null) return refused!;
    final state = next.team.vaults[vaultId]!, records = (body['records'] as List).cast<Json>();
    final keys = (body['sealed_keys'] as Json).cast<String, String>();
    if (!keys.keys.toSet().containsAll(state.access.keys) || keys.length != state.access.length) {
      return _error(422, 'team_event_refused');
    }
    final changed = records.any((record) {
      final current = vault.records[record['id']];
      return current?['version'] != record['version'] || current?['deleted'] != record['deleted'];
    });
    if (changed || body['revision'] != vault.revision) return _error(409, 'shared_vault_changed');
    if (records.any((record) => !_signatureHolds(team, vaultId, state.generation, account, record))) {
      return _error(422, 'invalid_request');
    }
    vault.records.clear();
    for (final record in records) {
      vault.records[record['id'] as String] = {...record, 'author': account.id, 'revision': ++vault.revision};
    }
    if (records.isEmpty) vault.revision++;
    vault.sealedKeys
      ..clear()
      ..addAll(keys);
    team.log = next;
    team.notices.removeWhere((notice) {
      if (notice['vault_id'] != vaultId) return false;
      final role = state.access[notice['account_id']];
      return role == null || (role == TeamRole.reader && notice['stays_as_reader'] == true);
    });
    return _done;
  }

  Object backup() => (
    teams: {
      for (final MapEntry(key: id, value: team) in teams.entries)
        id: FakeTeam(team.log)
          ..members.addAll(team.members)
          ..left.addAll(team.left)
          ..notices.addAll(team.notices)
          ..vaults.addAll({
            for (final MapEntry(key: vaultId, value: vault) in team.vaults.entries)
              vaultId: FakeSharedVault()
                ..revision = vault.revision
                ..records.addAll(vault.records)
                ..sealedKeys.addAll(vault.sealedKeys),
          }),
    },
    invitations: [
      for (final one in invitations) {...one},
    ],
  );

  void restore(Object backup) {
    final kept = backup as ({Map<String, FakeTeam> teams, List<Json> invitations});
    teams
      ..clear()
      ..addAll(kept.teams);
    invitations
      ..clear()
      ..addAll(kept.invitations);
    restoreNumber = '$restoreNumber, restored';
  }
}
