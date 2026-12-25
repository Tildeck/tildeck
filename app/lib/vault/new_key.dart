import '../ssh/keys.dart';
import '../ssh/private_keys.dart';
import 'models.dart';
import 'vault.dart';

Future<KeyEntry> newKeyEntry(
  Vault vault, {
  required String name,
  required String pem,
  String passphrase = '',
  bool savePassphrase = true,
  String? id,
}) async {
  final opened = passphrase.isEmpty
      ? openPrivateKey(pem)
      : await openPrivateKeyInBackground(pem, passphrase: passphrase);
  final own = KeyInfo.of(opened);
  final info = own.comment.isEmpty ? KeyInfo.of(opened, comment: name) : own;
  final kept = await keyForVault(pem, passphrase: passphrase, keepPassphrase: !savePassphrase);
  return KeyEntry(
    id: id ?? vault.newId(),
    name: name,
    privateKey: kept,
    passphrase: savePassphrase && privateKeyIsProtected(kept) ? passphrase : null,
    keyType: info.type,
    fingerprint: info.fingerprint,
    publicKey: info.publicKey,
  );
}
