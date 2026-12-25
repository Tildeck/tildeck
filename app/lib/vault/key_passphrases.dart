import 'models.dart';
import 'vault.dart';

typedef KeyUnlock = ({String passphrase, bool save});

class KeyPassphrases {
  KeyPassphrases._();

  static final _ofThisUnlock = Expando<KeyPassphrases>();

  static KeyPassphrases of(Vault vault) {
    final current = _ofThisUnlock[vault];
    if (current != null) return current;
    final started = KeyPassphrases._();
    void changed() {
      if (vault.status == VaultStatus.unlocked) return;
      vault.removeListener(changed);
      started._typed.clear();
      _ofThisUnlock[vault] = null;
    }

    vault.addListener(changed);
    return _ofThisUnlock[vault] = started;
  }

  final _typed = <String, String>{};

  String? operator [](KeyEntry key) => key.passphrase ?? _typed[key.id];
  void remember(String keyId, String passphrase) => _typed[keyId] = passphrase;
  void forget(String keyId) => _typed.remove(keyId);
}
