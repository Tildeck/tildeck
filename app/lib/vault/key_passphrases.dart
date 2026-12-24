import 'models.dart';
import 'vault.dart';

typedef KeyUnlock = ({String passphrase, bool save});

class KeyPassphrases {
  KeyPassphrases._(Vault vault) {
    vault.addListener(() {
      if (vault.status != VaultStatus.unlocked) _typed.clear();
    });
  }

  static final _byVault = Expando<KeyPassphrases>();
  static KeyPassphrases of(Vault vault) => _byVault[vault] ??= KeyPassphrases._(vault);

  final _typed = <String, String>{};

  String? operator [](KeyEntry key) => key.passphrase ?? _typed[key.id];
  void remember(String keyId, String passphrase) => _typed[keyId] = passphrase;
  void forget(String keyId) => _typed.remove(keyId);
}
