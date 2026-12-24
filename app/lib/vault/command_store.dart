import 'dart:async';

import 'models.dart';
import 'vault.dart';
import 'when_unlocked.dart';

/// The commands run on saved hosts, kept in the encrypted vault: one record
/// for each host and device, so two devices never write the same one.
/// New commands are saved together a little later, not one by one.
class CommandStore {
  CommandStore(this._vault) {
    _vault.addListener(_unlocked);
  }

  final Vault _vault;
  final _unsaved = <String, List<RanCommand>>{};
  Timer? _timer;

  static const perHost = 300;
  static const maxCharacters = 60000;
  static const _saveAfter = Duration(minutes: 1);

  bool get isOn => _vault.preferences.saveCommands ?? true;

  String get _device => _vault.account?.deviceId ?? '';

  void add(String hostId, String command) {
    if (_vault.isUnlocked && !isOn) return;
    _merge(_unsaved[hostId] ??= [], [(command: command, at: DateTime.now().millisecondsSinceEpoch ~/ 1000)]);
    _timer ??= Timer(_saveAfter, () => save().ignore());
  }

  static void _merge(List<RanCommand> into, Iterable<RanCommand> newer) {
    for (final c in newer) {
      into
        ..removeWhere((old) => old.command == c.command)
        ..add(c);
    }
  }

  void _unlocked() {
    if (_vault.isUnlocked && _unsaved.isNotEmpty) _timer ??= Timer(_saveAfter, () => save().ignore());
  }

  Future<void> save() async {
    _timer?.cancel();
    _timer = null;
    if (!_vault.isUnlocked) return;
    final batch = Map.of(_unsaved);
    _unsaved.clear();
    if (!isOn) return;
    for (final MapEntry(key: hostId, value: commands) in batch.entries) {
      if (_vault.entry<HostEntry>(hostId) == null) continue;
      final kept = _vault.commandHistories.where((h) => h.hostId == hostId && h.device == _device).firstOrNull;
      final all = [...?kept?.commands];
      _merge(all, commands);
      var characters = all.fold(0, (sum, c) => sum + c.command.length);
      while (all.length > perHost || characters > maxCharacters) {
        characters -= all.removeAt(0).command.length;
      }
      await _vault.put(
        CommandHistoryEntry(id: kept?.id ?? _vault.newId(), hostId: hostId, device: _device, commands: all),
      );
    }
    for (final history in _vault.commandHistories) {
      if (_vault.entry<HostEntry>(history.hostId) == null) await _vault.delete(history.id);
    }
  }

  /// Every command, newest first, each once for a host; of [hostId] alone
  /// when given.
  List<({String hostId, String command})> commands({String? hostId}) {
    final byHost = <String, List<RanCommand>>{};
    for (final history in _vault.commandHistories) {
      if (hostId != null && history.hostId != hostId) continue;
      (byHost[history.hostId] ??= []).addAll(history.commands);
    }
    for (final MapEntry(:key, :value) in _unsaved.entries) {
      if (hostId == null || hostId == key) (byHost[key] ??= []).addAll(value);
    }
    final all = [
      for (final MapEntry(:key, :value) in byHost.entries)
        for (final c in value) (hostId: key, command: c.command, at: c.at),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final seen = <(String, String)>{};
    return [
      for (final c in all)
        if (seen.add((c.hostId, c.command))) (hostId: c.hostId, command: c.command),
    ];
  }

  /// Deletes every saved command, those of other devices too.
  Future<void> clear() {
    _unsaved.clear();
    return clearSaved(_vault);
  }

  static Future<void> clearSaved(Vault vault) async {
    for (final history in vault.commandHistories) {
      await vault.delete(history.id);
    }
  }

  void dispose() {
    _timer?.cancel();
    _vault.removeListener(_unlocked);
    save().ignore();
  }
}
