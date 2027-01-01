import 'package:flutter/foundation.dart' show VoidCallback;

import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'file_browser.dart';
import 'ssh_connector.dart' show ConnectionProtocol;
import 'terminal_session.dart';

class _HistoryWriter {
  _HistoryWriter(this.vault);

  final PersonalVault vault;
  final _unsaved = <String, ConnectionLogEntry>{};

  void _save() {
    if (vault.status == VaultStatus.missing) {
      vault.removeListener(_save);
      return _unsaved.clear();
    }
    if (!vault.isUnlocked || _unsaved.isEmpty) return;
    vault.removeListener(_save);
    final entries = _unsaved.values.toList();
    _unsaved.clear();
    for (final entry in entries) {
      vault.logConnection(entry.changedBy({'host_id': vault.refNow(entry.hostId)}) as ConnectionLogEntry).ignore();
    }
  }

  void write(ConnectionLogEntry entry) {
    if (_unsaved.isEmpty) vault.addListener(_save);
    _unsaved[entry.id] = entry;
    _save();
  }
}

VoidCallback recordFilesHistory(
  PersonalVault vault,
  FileBrowser browser, {
  required ({String label, String? agentId}) Function() server,
  String? hostId,
  DateTime Function() now = DateTime.now,
}) {
  final write = _HistoryWriter(vault).write;
  ConnectionLogEntry? open;

  void end({required bool failed}) {
    if (open case final entry?) write(entry.ended(now(), failed: failed));
    open = null;
  }

  void changed() {
    final connected = browser.store.connected;
    if (connected == (open != null)) return;
    if (!connected) return end(failed: browser.store.reconnection.problem != null);
    final (:label, :agentId) = server();
    final entry = open = ConnectionLogEntry(
      id: vault.newId(),
      hostId: hostId,
      label: label,
      startedAt: now(),
      device: vault.account?.deviceName,
      protocol: ConnectionProtocol.ssh,
      files: true,
      agentId: agentId,
    );
    write(entry);
  }

  browser.addListener(changed);
  return () {
    browser.removeListener(changed);
    end(failed: false);
  };
}

void recordHistory(PersonalVault vault, TerminalSession session, {DateTime Function() now = DateTime.now}) {
  final write = _HistoryWriter(vault).write;

  ConnectionLogEntry started() => ConnectionLogEntry(
    id: vault.newId(),
    hostId: session.target.hostId,
    label: session.target.label,
    startedAt: now(),
    device: vault.account?.deviceName,
    protocol: session.target.protocol,
    agentId: session.target.site?.agentId,
  );

  ConnectionLogEntry? open;
  var last = SessionState.connecting;
  var automatic = false;

  void changed() {
    final state = session.state;
    if (state == last) return;
    last = state;
    switch (state) {
      case SessionState.connecting:
        automatic = session.reconnectAttempt > 0;
      case SessionState.connected:
        final entry = open = started();
        session.log?.addConnection(entry.id);
        write(entry);
      case SessionState.closed:
        final failed = session.problem != null;
        if (open case final entry?) {
          write(entry.ended(now(), failed: failed));
        } else if (!automatic) {
          write(started().ended(now(), failed: failed));
        }
        open = null;
    }
  }

  session.addListener(changed);
}
