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

  Future<T> whileUnlocked<T>(Future<T> Function(UnlockedSpan span) work, {required Future<void> until}) async {
    final span = UnlockedSpan._();
    until.then((_) => span._end()).ignore();
    await Future.any([whenUnlocked(), span.over]);
    void changed() {
      if (!isUnlocked) span._end();
    }

    addListener(changed);
    changed();
    try {
      return await work(span);
    } finally {
      removeListener(changed);
      span._end();
    }
  }
}

class UnlockedSpan {
  UnlockedSpan._();

  final _over = Completer<void>();

  bool get isOver => _over.isCompleted;

  Future<void> get over => _over.future;

  void _end() {
    if (!isOver) _over.complete();
  }
}
