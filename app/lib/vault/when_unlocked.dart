import 'dart:async';

import 'vault.dart';

extension WhenUnlocked on Vault {
  bool get isUnlocked => status == VaultStatus.unlocked;

  Future<void> whenUnlocked() {
    if (isUnlocked) return Future.value();
    final opened = Completer<void>();
    void changed() {
      if (!isUnlocked) return;
      removeListener(changed);
      opened.complete();
    }

    addListener(changed);
    return opened.future;
  }
}
