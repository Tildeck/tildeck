import 'package:flutter/foundation.dart';

import 'vault.dart';

class ShownVaults extends ChangeNotifier {
  ShownVaults._(this._personal) {
    _personal.addListener(_onVault);
  }

  static final _ofVault = Expando<ShownVaults>();

  static ShownVaults of(PersonalVault personal) => _ofVault[personal] ??= ShownVaults._(personal);

  final PersonalVault _personal;
  Vault? _only;

  Vault? get only => _personal.allVaults.contains(_only) ? _only : null;

  List<Vault> get all => switch (only) {
    final only? => [only],
    null => _personal.allVaults,
  };

  Vault? get forNewEntries => switch (only) {
    null => _personal,
    final only when only.takesChanges => only,
    _ => null,
  };

  void show(Vault? only) {
    if (only == _only) return;
    _only = only;
    notifyListeners();
  }

  void _onVault() {
    if (_personal.status != VaultStatus.unlocked) _only = null;
  }
}
