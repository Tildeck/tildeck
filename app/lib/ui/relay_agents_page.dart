import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../platform/secret_clipboard.dart';
import '../sync/relay_agents.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart' show accountErrorText, momentText;
import 'entry_users.dart';
import 'key_editor.dart' show busyLabel, dialogProblem;
import 'name_dialog.dart';
import 'password_pages.dart';
import 'vault_screen.dart' show ErrorLine;

String relayErrorText(AppLocalizations t, Object error) => switch (error) {
  RelayNotSaved() => t.vaultNotCreated,
  SyncFailure(status: 401) => t.relaySignedOut,
  SyncFailure(code: 'email_not_verified') => t.relayEmailNotConfirmed,
  SyncFailure(code: 'relay_disabled') => t.errRelayTurnedOff,
  SyncFailure(code: 'relay_too_many_agents') => t.relayTooMany,
  _ => accountErrorText(t, error),
};

Future<bool> confirmRemovingRelay(
  BuildContext context,
  PersonalVault vault, {
  required String agentId,
  required String name,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _RemoveRelay(vault: vault, agentId: agentId, name: name),
    ) ??
    false;

class _RemoveRelay extends StatefulWidget {
  const _RemoveRelay({required this.vault, required this.agentId, required this.name});

  final PersonalVault vault;
  final String agentId;
  final String name;

  @override
  State<_RemoveRelay> createState() => _RemoveRelayState();
}

class _RemoveRelayState extends State<_RemoveRelay> {
  late final _users = EntryUsers.of(widget.vault, {
    for (final relay in widget.vault.relays)
      if (relay.agentId == widget.agentId) relay.id,
  });
  var _working = false;
  String? _problem;

  Future<void> _remove() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _working = true;
      _problem = null;
    });
    try {
      await RelayAgents.of(widget.vault).remove(widget.agentId);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _problem = relayErrorText(t, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.relayRemoveTitle(widget.name)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(t.relayRemoveBody),
              if (!_users.isEmpty) ...[
                const SizedBox(height: 12),
                Text(t.deleteUsedIntro),
                const SizedBox(height: 10),
                EntryUsersList(key: const ValueKey('usedBy'), users: _users),
                const SizedBox(height: 6),
                Text(t.deleteUsedConnection),
              ],
              if (_problem case final problem?) dialogProblem(context, problem),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _working ? null : () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmRemoveRelay'),
          style: FilledButton.styleFrom(backgroundColor: context.colors.danger),
          onPressed: _working ? null : _remove,
          child: busyLabel(_working, t.removeDevice),
        ),
      ],
    );
  }
}

class RelayAgentsPage extends StatefulWidget {
  const RelayAgentsPage({super.key, required this.vault, this.refreshEvery = const Duration(seconds: 5)});

  final PersonalVault vault;
  final Duration refreshEvery;

  @override
  State<RelayAgentsPage> createState() => _RelayAgentsPageState();
}

class _RelayAgentsPageState extends State<RelayAgentsPage> {
  late final _agents = RelayAgents.of(widget.vault);
  Timer? _timer;
  List<api.RelayAgentView>? _onServer;
  NewRelay? _setup;
  Object? _loadFailure;
  Object? _addFailure;
  var _adding = false;
  var _latest = 0;
  var _answered = 0;

  static const _answerTimeout = Duration(seconds: 15);

  @override
  void initState() {
    super.initState();
    widget.vault.addListener(_onVault);
    _refresh();
  }

  @override
  void dispose() {
    widget.vault.removeListener(_onVault);
    _timer?.cancel();
    super.dispose();
  }

  void _onVault() {
    if (widget.vault.isUnlocked) {
      if (_timer == null) _refresh();
    } else {
      _timer?.cancel();
      _timer = null;
      _setup = null;
    }
    setState(() {});
  }

  void _refresh() {
    _timer?.cancel();
    _timer = Timer.periodic(widget.refreshEvery, (_) {
      if (_answered == _latest) _load();
    });
    _load();
  }

  Future<void> _load() async {
    final request = ++_latest;
    List<api.RelayAgentView>? onServer;
    Object? failure;
    try {
      onServer = await _agents.onServer().timeout(_answerTimeout, onTimeout: () => throw const SyncFailure(0, null));
    } catch (e) {
      failure = e;
    }
    if (!mounted || request != _latest) return;
    if (failure is SyncFailure && !failure.unreachable) _timer?.cancel();
    setState(() {
      _answered = request;
      _onServer = onServer ?? _onServer;
      _loadFailure = failure;
    });
  }

  Future<void> _add() async {
    final t = AppLocalizations.of(context);
    final name = await showNameDialog(
      context,
      title: t.relayAdd,
      label: t.forwardNameLabel,
      help: t.relayNameHelp,
      problemWith: (name) => name.runes.length > 100 ? t.relayNameTooLong : null,
    );
    if (name == null || !mounted) return;
    setState(() {
      _adding = true;
      _addFailure = null;
    });
    try {
      final added = await _agents.add(name);
      if (mounted && widget.vault.isUnlocked) _setup = added;
    } catch (e) {
      _addFailure = e;
    }
    if (!mounted) return;
    setState(() => _adding = false);
    if (widget.vault.isUnlocked) _refresh();
  }

  Future<void> _remove(RelayAgent agent) async {
    if (await confirmRemovingRelay(context, widget.vault, agentId: agent.agentId, name: agent.name) && mounted) {
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    if (_setup case final setup?) return _RelaySetup(setup, onDone: () => setState(() => _setup = null));
    if (!widget.vault.isUnlocked) return const PasswordFrame(child: SizedBox.shrink());
    final onServer = _onServer;
    final failure = _addFailure ?? _loadFailure;
    final agents = _agents.withVault(onServer ?? const []);
    return PasswordScreen(
      title: t.relayAgentsTitle,
      intro: t.relayAgentsIntro,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const ValueKey('addRelay'),
            onPressed: _adding ? null : _add,
            icon: const Icon(Icons.add_rounded),
            label: busyLabel(_adding, t.relayAdd),
          ),
        ),
        ErrorLine(failure == null ? null : relayErrorText(t, failure), key: const ValueKey('relayError')),
        const SizedBox(height: 16),
        if (onServer == null && _loadFailure == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (agents.isEmpty && onServer != null)
          Text(t.relayNone, style: TextStyle(color: context.colors.muted)),
        for (final agent in agents) _tile(t, agent, known: onServer != null),
      ],
    );
  }

  Widget _tile(AppLocalizations t, RelayAgent agent, {required bool known}) {
    final c = context.colors;
    final onServer = agent.onServer;
    final online = onServer?.online ?? false;
    final state = switch (onServer) {
      null => known ? t.relayNotOnServer : null,
      _ when online => t.statusConnected,
      api.RelayAgentView(lastSeenAt: final seen?) => t.relayOfflineSince(momentText(t, seen)),
      _ => t.relayNeverConnected,
    };
    return Container(
      key: ValueKey('relay-${agent.agentId}'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.cardLine),
      ),
      child: Row(
        children: [
          Icon(Icons.lan_outlined, color: online ? c.success : c.muted),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(agent.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                if (state != null) Text(state, style: TextStyle(color: online ? c.success : c.muted, fontSize: 13)),
                if (agent.inVault == null) Text(t.relayNotInVault, style: TextStyle(color: c.muted, fontSize: 13)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            key: ValueKey('removeRelay-${agent.agentId}'),
            onPressed: () => _remove(agent),
            child: Text(t.removeDevice),
          ),
        ],
      ),
    );
  }
}

class _RelaySetup extends StatelessWidget {
  const _RelaySetup(this.relay, {required this.onDone});

  final NewRelay relay;
  final VoidCallback onDone;

  static const _folder = '~/tildeck-agent';

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final compose = 'https://raw.githubusercontent.com/Tildeck/tildeck/v${relay.version}/agent/docker-compose.yml';
    return PasswordScreen(
      title: t.relaySetupTitle(relay.name),
      intro: t.relaySetupIntro,
      children: [
        _step(
          context,
          1,
          t.relaySetupFiles,
          'mkdir -p $_folder && cd $_folder &&\n'
          '(test -e docker-compose.yml ||\n'
          '(curl -fsSL -o docker-compose.yml.part $compose &&\n'
          'mv docker-compose.yml.part docker-compose.yml)) &&\n'
          '(umask 077; touch .env)',
        ),
        _step(
          context,
          2,
          t.relaySetupValues,
          'TILDECK_VERSION=${relay.version}\n'
          'TILDECK_SERVER=${relay.server}\n'
          'TILDECK_AGENT_TOKEN=${relay.token}\n'
          'TILDECK_ALLOW=',
        ),
        _step(context, 3, t.relaySetupStart, 'cd $_folder && docker compose up -d --wait'),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(key: const ValueKey('relaySetupDone'), onPressed: onDone, child: Text(t.done)),
        ),
      ],
    );
  }

  Widget _step(BuildContext context, int number, String what, String lines) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('$number. $what', style: const TextStyle(fontWeight: FontWeight.w700, height: 1.4)),
              ),
              IconButton(
                key: ValueKey('copyRelayStep-$number'),
                tooltip: t.copy,
                icon: const Icon(Icons.copy_rounded, size: 18),
                onPressed: () {
                  copySecret(lines);
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.copied)));
                },
              ),
            ],
          ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.panel,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.cardLine),
            ),
            child: SelectableText(
              lines,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.left,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}
