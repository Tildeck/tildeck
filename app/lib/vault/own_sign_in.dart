import '../ssh/known_hosts.dart' show KnownHost;
import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

class OwnSignIn {
  const OwnSignIn._({required this.username, this.choice, this.password, this.key});

  factory OwnSignIn.of(SharedVault shared, HostEntry host) {
    final personal = shared.personal;
    final choice = personal.ownSignInFor(shared, host.id);
    final identity = personal.entry<IdentityEntry>(choice?.identityId);
    final unconfirmed = OwnSignIn._(
      username: identity?.username ?? choice?.username ?? SignIn.of(shared, host).username,
      choice: choice,
    );
    if (choice == null || choice.identityId != null && identity == null) return unconfirmed;
    final keyId = identity == null ? choice.keyId : identity.keyId;
    final password = identity == null ? choice.password : identity.password;
    final key = personal.entry<KeyEntry>(keyId);
    final isMissingItsKey = keyId != null && key == null;
    final couldReachAnyServer = password != null && choice.serverKey == null;
    if (isMissingItsKey || couldReachAnyServer) return unconfirmed;
    return OwnSignIn._(username: unconfirmed.username, choice: choice, password: password, key: key);
  }

  final String username;
  final OwnSignInForSharedHostEntry? choice;
  final String? password;
  final KeyEntry? key;

  OwnSignIn get unconfirmed => OwnSignIn._(username: username, choice: choice);
}

void Function(KnownHost serverKey) keepingOwnSignIn(
  PersonalVault personal,
  OwnSignInForSharedHostEntry choice, {
  required bool sendsPassword,
  required OwnSignInForSharedHostEntry? replacing,
}) {
  var lastSeen = replacing;
  return (serverKey) => personal
      .keepOwnSignIn(choice, serverKey: sendsPassword ? serverKey : null, replacing: lastSeen)
      .then((kept) => lastSeen = kept)
      .ignore();
}
