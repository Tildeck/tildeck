import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

class KnownPasswords {
  KnownPasswords(Vault? vault, {required String? hostId, String? signedInWith, Iterable<String> typed = const []})
    : all = {
        ...typed,
        for (final saved in [signedInWith, ...?vault?._passwordsOf(hostId)])
          if (saved != null && saved.length >= _shortestToldFromAWord) saved,
      };

  static const _shortestToldFromAWord = 8;

  final Set<String> all;

  bool areIn(String text) => all.any(text.contains);
}

extension on Vault {
  Iterable<String?> _passwordsOf(String? hostId) => [
    for (final identity in identities) identity.password,
    if (entry<HostEntry>(hostId) case final host?)
      for (final way in [host, host.overTelnet]) SignIn.of(this, way).password,
  ];
}
