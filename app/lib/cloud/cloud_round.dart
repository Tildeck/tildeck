import 'dart:async';

import '../teams/teams.dart';
import '../vault/vault.dart';
import 'cloud_refresher.dart';

class CloudRound {
  CloudRound(this.teams) : _wasOpen = teams.vault.status == VaultStatus.unlocked;

  final Teams teams;
  Timer? _timer;
  bool _wasOpen;

  PersonalVault get _vault => teams.vault;

  static const _every = Duration(minutes: 5);

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(_every, (_) => run().ignore());
    _vault.addListener(_onVault);
    if (_wasOpen) _runOnceOpen().ignore();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _vault.removeListener(_onVault);
  }

  void _onVault() {
    final wasOpen = _wasOpen;
    _wasOpen = _vault.status == VaultStatus.unlocked;
    if (_wasOpen && !wasOpen) _runOnceOpen().ignore();
  }

  Future<void> _runOnceOpen() async {
    await teams.whenOpen();
    if (_timer != null) await run();
  }

  bool _isInOrder(Vault vault) => vault is! SharedVault || teams.isInOrder(vault) && vault.serverBehind.isEmpty;

  Future<void> run() async {
    if (!_vault.allVaults.any((vault) => CloudRefresher.of(vault).hasDue)) return;
    final synced = await _vault.refreshNow?.call() ?? const {};
    await Future.wait([
      for (final vault in synced) CloudRefresher.of(vault).refreshDue(isInOrder: () => _isInOrder(vault)),
    ]);
  }
}
