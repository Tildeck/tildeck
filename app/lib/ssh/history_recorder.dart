import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'terminal_session.dart';

void recordHistory(Vault vault, TerminalSession session, {DateTime Function() now = DateTime.now}) {
  final unsaved = <String, ConnectionLogEntry>{};

  void save() {
    if (vault.status == VaultStatus.missing) {
      vault.removeListener(save);
      return unsaved.clear();
    }
    if (!vault.isUnlocked || unsaved.isEmpty) return;
    vault.removeListener(save);
    final entries = unsaved.values.toList();
    unsaved.clear();
    for (final entry in entries) {
      vault.logConnection(entry).ignore();
    }
  }

  void write(ConnectionLogEntry entry) {
    if (unsaved.isEmpty) vault.addListener(save);
    unsaved[entry.id] = entry;
    save();
  }

  ConnectionLogEntry started() => ConnectionLogEntry(
    id: vault.newId(),
    hostId: session.target.hostId,
    label: session.target.label,
    startedAt: now(),
    device: vault.account?.deviceName,
    protocol: session.target.protocol,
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
