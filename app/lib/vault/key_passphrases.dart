import 'models.dart';
import 'take_back.dart';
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

  String? operator [](KeyEntry key) => key.passphrase ?? _typed[key.privateKey];
  void remember(String privateKey, String passphrase) => _typed[privateKey] = passphrase;
}

Future<bool> changeUnlessReplaced(Vault vault, KeyEntry key, Map<String, Object?> change) async {
  final latest = vault.entry<KeyEntry>(key.id);
  if (latest == null || latest.privateKey != key.privateKey || !vault.takesChanges) return false;
  await changeForNow(vault, entries: [latest.changedBy(change)]);
  return true;
}
