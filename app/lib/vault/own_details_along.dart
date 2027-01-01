import '../ssh/known_hosts.dart' show KnownHosts;
import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

List<EntryOfOneAccount> ownDetailsFor(Vault from, Set<String> hostIds) => [
  if (from is SharedVault)
    for (final entry in from.personal.everything)
      if (entry
          case OwnSignInForSharedHostEntry(:final ownAccount, :final vault, :final hostId) ||
              OwnKeyForSharedHostEntry(:final ownAccount, :final vault, :final hostId)
          when ownAccount == from.account && vault == from.vaultId && hostIds.contains(hostId))
        entry as EntryOfOneAccount,
];

EntryOfOneAccount? ownDetailsInUse(Vault from, String hostId) {
  final host = from.entry<HostEntry>(hostId);
  if (from is! SharedVault || host == null || !host.isSsh) return null;
  if (signsInAsTheUser(from, host)) return from.personal.ownSignInFor(from, hostId);
  return SignIn.of(from, host).isLeftToTheUser ? from.personal.ownKeyChoiceFor(from, hostId) : null;
}

EntryOfOneAccount? ownDetailsIn(SharedVault target, Vault from, String hostId, {required String copyId}) {
  final details = ownDetailsInUse(from, hostId);
  return details == null
      ? null
      : VaultEntry.fromJson(target.personal.newId(), details.type, {
              ...details.dataJson(),
              'own_account': target.account,
              'vault': target.vaultId,
              'shared_host_id': copyId,
            })
            as EntryOfOneAccount;
}

Map<String, Object?>? ownDetailsAsTheHosts(Vault from, Vault target, String hostId) {
  if (target is! PersonalVault) return null;
  switch (ownDetailsInUse(from, hostId)) {
    case OwnKeyForSharedHostEntry(:final keyId) when target.entry<KeyEntry>(keyId) != null:
      return _signInWith(SignIn.of(from, from.entry<HostEntry>(hostId)!).username, keyId: keyId);
    case final OwnSignInForSharedHostEntry own:
      if (own.identityId != null) {
        final identity = target.entry<IdentityEntry>(own.identityId);
        if (identity == null || identity.password != null && _isTrustedWithAnotherKey(from, target, own)) return null;
        return _signInWith(identity.username, identityId: identity.id);
      }
      if (target.entry<KeyEntry>(own.keyId) != null) return _signInWith(own.username, keyId: own.keyId);
      if (own.password == null || _isTrustedWithAnotherKey(from, target, own)) return null;
      return _signInWith(own.username, password: own.password);
    default:
      return null;
  }
}

Map<String, Object?> _signInWith(String username, {String? identityId, String? keyId, String? password}) => {
  'username': username,
  'identity_id': identityId,
  'key_id': keyId,
  'password': password,
  'auth': (keyId == null ? HostAuth.password : HostAuth.key).name,
};

bool _isTrustedWithAnotherKey(Vault from, PersonalVault target, OwnSignInForSharedHostEntry own) {
  final host = withAddressInTheVault(from, from.entry<HostEntry>(own.hostId)!);
  final address = KnownHosts.keyFor(host.host, host.port);
  return target.knownHosts.any(
    (known) => KnownHosts.keyFor(known.host, known.port) == address && known.fingerprint != own.serverKey?.fingerprint,
  );
}
