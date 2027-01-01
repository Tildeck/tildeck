import 'dart:async';
import 'dart:io';

import 'known_passwords.dart';
import 'models.dart';
import 'outside_text.dart';
import 'vault.dart';
import 'when_unlocked.dart';

class CommandStore {
  CommandStore(this._vault) {
    _vault.addListener(_unlocked);
    _vault.beforeClosing.add(_saveBeforeClosing);
    _vault.beforeMovingHosts.add(save);
  }

  final PersonalVault _vault;
  final _unsaved = <String, List<RanCommand>>{};
  Timer? _timer;
  Future<void>? _saving;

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

  Map<String, List<RanCommand>> _unsavedByHost() {
    final byHost = <String, List<RanCommand>>{};
    for (final MapEntry(key: hostId, value: commands) in _unsaved.entries) {
      _merge(byHost[_vault.refNow(hostId)!] ??= [], commands);
    }
    return byHost;
  }

  void _unlocked() {
    if (_vault.isUnlocked && _unsaved.isNotEmpty) _timer ??= Timer(_saveAfter, () => save().ignore());
  }

  void _saveBeforeClosing() => save().ignore();

  Future<void> save() {
    late final Future<void> latest;
    latest = Future.wait([?_saving, _saveUnsaved()]).whenComplete(() {
      if (identical(_saving, latest)) _saving = null;
    });
    return _saving = latest;
  }

  Future<void> _saveUnsaved() async {
    _timer?.cancel();
    _timer = null;
    if (!_vault.isUnlocked) return;
    final batch = _unsavedByHost();
    _unsaved.clear();
    if (!isOn) return;
    final histories = <CommandHistoryEntry>[];
    for (final MapEntry(key: hostId, value: commands) in batch.entries) {
      if (_vault.placeOf(hostId) == null) continue;
      final kept = _vault.commandHistories.where((h) => h.hostId == hostId && h.device == _device).firstOrNull;
      final all = [...?kept?.commands];
      _merge(all, commands);
      var characters = all.fold(0, (sum, c) => sum + c.command.length);
      while (all.length > perHost || characters > maxCharacters) {
        characters -= all.removeAt(0).command.length;
      }
      histories.add(
        CommandHistoryEntry(id: kept?.id ?? _vault.newId(), hostId: hostId, device: _device, commands: all),
      );
    }
    final ofDeletedHosts = [
      for (final history in _vault.commandHistories)
        if (_vault.hasLost(history.hostId)) history.id,
    ];
    if (histories.isEmpty && ofDeletedHosts.isEmpty) return;
    try {
      await _vault.putAll(histories, deleting: ofDeletedHosts);
    } on FileSystemException {
      batch.forEach((hostId, commands) => _merge(commands, _unsaved[hostId] ?? const []));
      _unsaved.addAll(batch);
      rethrow;
    }
  }

  List<({String hostId, String command})> commands({String? hostId}) {
    final byHost = <String, List<RanCommand>>{};
    for (final history in _vault.commandHistories) {
      if (hostId != null && history.hostId != hostId) continue;
      (byHost[history.hostId] ??= []).addAll(history.commands);
    }
    for (final MapEntry(:key, :value) in _unsavedByHost().entries) {
      if (hostId == null || hostId == key) (byHost[key] ??= []).addAll(value);
    }
    final all = [
      for (final MapEntry(:key, :value) in byHost.entries)
        if (KnownPasswords(_vault, hostId: key) case final passwords)
          for (final c in value)
            if (visibleCommand(c.command) case final command when !passwords.areIn(command))
              (hostId: key, command: command, at: c.at),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final seen = <(String, String)>{};
    return [
      for (final c in all)
        if (seen.add((c.hostId, c.command))) (hostId: c.hostId, command: c.command),
    ];
  }

  Future<void> clear() {
    _unsaved.clear();
    return clearSaved(_vault);
  }

  static Future<void> clearSaved(PersonalVault vault) =>
      vault.putAll(const [], deleting: [for (final history in vault.commandHistories) history.id]);

  void dispose() {
    _timer?.cancel();
    _vault.removeListener(_unlocked);
    _vault.beforeClosing.remove(_saveBeforeClosing);
    _vault.beforeMovingHosts.remove(save);
    save().ignore();
  }
}
