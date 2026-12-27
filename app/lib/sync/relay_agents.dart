import 'package:tildeck_api/api.dart' as api;

import '../server_check.dart' show ServerFailed, ServerProblem;
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'sync_server.dart';

class RelayAgent {
  const RelayAgent({required this.agentId, required this.name, this.onServer, this.inVault});

  final String agentId;
  final String name;
  final api.RelayAgentView? onServer;
  final RelayEntry? inVault;
}

class NewRelay {
  const NewRelay({required this.name, required this.server, required this.version, required this.token});

  final String name;
  final String server;
  final String version;
  final String token;
}

class RelayNotSaved implements Exception {
  const RelayNotSaved();
}

class RelayAgents {
  RelayAgents._(this._vault);

  static final _ofVault = Expando<RelayAgents>();

  static RelayAgents of(PersonalVault vault) => _ofVault[vault] ??= RelayAgents._(vault);

  final PersonalVault _vault;
  SyncServer Function(String address) serverFor = SyncServer.new;

  static const _signedOut = SyncFailure(401, 'unauthorized');
  static final _releaseSafeInShell = RegExp(r'^\d+\.\d+\.\d+$');
  static final _tokenSafeInEnvFile = RegExp(r'^[A-Za-z0-9_-]+$');

  Future<List<api.RelayAgentView>> onServer() async {
    final account = _vault.account;
    if (account == null) throw _signedOut;
    return serverFor(account.server).relays(account.token);
  }

  List<RelayAgent> withVault(List<api.RelayAgentView> onServer) {
    final inVault = {for (final relay in _vault.relays) relay.agentId: relay};
    return [
      for (final agent in onServer)
        RelayAgent(agentId: agent.id, name: agent.name, onServer: agent, inVault: inVault.remove(agent.id)),
      for (final relay in inVault.values) RelayAgent(agentId: relay.agentId, name: relay.name, inVault: relay),
    ];
  }

  Future<NewRelay> add(String name) async {
    final account = _vault.account;
    if (account == null) throw _signedOut;
    final server = serverFor(account.server);
    final version = await server.version();
    if (!_releaseSafeInShell.hasMatch(version)) throw const ServerFailed(ServerProblem.notTildeck);
    final added = await server.addRelay(account.token, name);
    try {
      if (!_tokenSafeInEnvFile.hasMatch(added.token)) throw const RelayNotSaved();
      if (!account.isSameSignIn(_vault.account)) throw const RelayNotSaved();
      await _vault.putAllOrNone([RelayEntry(id: _vault.newId(), name: added.agent.name, agentId: added.agent.id)]);
    } catch (_) {
      server.removeRelay(account.token, added.agent.id).ignore();
      throw const RelayNotSaved();
    }
    return NewRelay(name: added.agent.name, server: account.server, version: version, token: added.token);
  }

  Future<void> remove(String agentId) async {
    if (_vault.account case final account?) {
      try {
        await serverFor(account.server).removeRelay(account.token, agentId);
      } on SyncFailure catch (e) {
        if (e.code != 'relay_agent_not_found') rethrow;
      }
    }
    if (!_vault.isUnlocked) return;
    final entries = [
      for (final relay in _vault.relays)
        if (relay.agentId == agentId) relay.id,
    ];
    if (entries.isEmpty) return;
    try {
      await _vault.putAllOrNone(const [], deleting: entries);
    } catch (_) {
      throw const RelayNotSaved();
    }
  }
}
