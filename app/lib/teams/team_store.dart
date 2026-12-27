import 'dart:convert';
import 'dart:io';

import '../vault/vault.dart';
import 'shared_team.dart';
import 'team_crypto.dart';

enum EndOfAccess { teamDeleted, takenOffTeam, vaultDeleted, takenOffVault }

typedef EndedAccess = ({EndOfAccess why, String team, String? vault, int droppedChanges});

class TeamCopiesUnreadable implements Exception {
  const TeamCopiesUnreadable();
}

class StoredTeams {
  const StoredTeams({required this.account, required this.teams, required this.ended});

  final String account;
  final List<SharedTeam> teams;
  final List<EndedAccess> ended;
}

class TeamStore {
  TeamStore(this.vault);

  final PersonalVault vault;

  static const _formatVersion = 1;

  Future<Directory> get _folder async => Directory('${(await vault.resolveFile()).parent.path}/teams');
  Future<File> get _list async => File('${(await _folder).path}/teams.json');
  Future<File> fileOf(String sharedVault) async => File('${(await _folder).path}/$sharedVault.json');

  Future<bool> get hasVaults async {
    final folder = await _folder;
    if (!await folder.exists()) return false;
    final list = await _list;
    return folder.list().any((file) => file.path.endsWith('.json') && file.uri != list.uri);
  }

  Future<StoredTeams?> load(TeamCrypto crypto) async {
    final file = await _list;
    if (!await file.exists()) return null;
    try {
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (j['format'] != _formatVersion) throw const TeamCopiesUnreadable();
      if (j['personal_vault'] != vault.vaultId) return null;
      final account = j['account'] as String;
      final teams = [
        for (final team in (j['teams'] as List).cast<Map<String, dynamic>>())
          SharedTeam.fromJson(crypto, account, team),
      ];
      for (final team in teams) {
        await _loadVaults(team);
      }
      return StoredTeams(
        account: account,
        teams: teams,
        ended: [
          for (final one in (j['ended'] as List).cast<Map<String, dynamic>>())
            (
              why: EndOfAccess.values.byName(one['why'] as String),
              team: one['team'] as String,
              vault: null,
              droppedChanges: one['dropped_changes'] as int,
            ),
        ],
      );
    } on Exception {
      throw const TeamCopiesUnreadable();
    } on TypeError {
      throw const TeamCopiesUnreadable();
    } on ArgumentError {
      throw const TeamCopiesUnreadable();
    }
  }

  Future<void> _loadVaults(SharedTeam team) async {
    final ids = {
      for (final log in [team.log, ...team.beforeRestores]) ...log.team.vaults.keys,
    };
    for (final id in ids) {
      final file = await fileOf(id);
      if (!await file.exists()) continue;
      final copy = await SharedVault.load(file, vault);
      if (copy.team == team.id && copy.vaultId == id && copy.account == team.account) team.vaults[id] = copy;
    }
  }

  Future<void> save(StoredTeams stored) async {
    final file = await _list;
    await file.parent.create(recursive: true);
    final unfinished = File('${file.path}.$pid.tmp');
    await unfinished.writeAsString(
      jsonEncode({
        'format': _formatVersion,
        'personal_vault': vault.vaultId,
        'account': stored.account,
        'teams': [for (final team in stored.teams) team.toJson()],
        'ended': [
          for (final one in stored.ended)
            {'why': one.why.name, 'team': one.team, 'dropped_changes': one.droppedChanges},
        ],
      }),
      flush: true,
    );
    await unfinished.rename(file.path);
  }

  Future<void> deleteAll() async {
    final folder = await _folder;
    if (await folder.exists()) await folder.delete(recursive: true);
  }
}
