import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

class KnownPasswords {
  KnownPasswords(
    Vault? vault, {
    required String? hostId,
    String? address,
    String? signedInWith,
    Iterable<String> typed = const [],
  }) : all = {
         ...typed,
         for (final saved in [signedInWith, ...?vault?._passwordsOn(hostId, address)])
           if (saved != null && saved.length >= _shortestToldFromAWord) saved,
       };

  static const _shortestToldFromAWord = 8;

  final Set<String> all;

  bool areIn(String text) => all.any(text.contains);
}

extension on Vault {
  Iterable<String?> _passwordsOn(String? hostId, String? address) {
    final host = entry<HostEntry>(hostId);
    return [
      for (final identity in identities) identity.password,
      for (final sameServer in {?host, ...hostsAt(address ?? host?.host ?? '')})
        for (final way in [sameServer, sameServer.overTelnet]) SignIn.of(this, way).password,
    ];
  }
}
