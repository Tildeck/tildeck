import 'host_settings.dart';
import 'own_sign_in.dart';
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
         for (final saved in [signedInWith, ...?vault?.personal._passwordsOn(hostId, address)])
           if (saved != null && saved.length >= _shortestToldFromAWord) saved,
       };

  static const _shortestToldFromAWord = 8;

  final Set<String> all;

  bool areIn(String text) => all.any(text.contains);
}

extension on PersonalVault {
  Iterable<String?> _passwordsOn(String? hostRef, String? address) {
    final place = placeOf(hostRef);
    return [
      if (place case (vault: final SharedVault shared, :final host)) OwnSignIn.of(shared, host).password,
      for (final vault in {this, ?place?.vault}) ...[
        for (final identity in vault.identities) identity.password,
        if (vault == place?.vault)
          for (final database in vault.databasesOn(place!.host.id)) database.password,
        for (final sameServer in {
          if (vault == place?.vault) ?place?.host,
          ...vault.hostsAt(address ?? place?.host.host ?? ''),
        })
          for (final way in [sameServer, sameServer.overTelnet]) SignIn.of(vault, way).password,
      ],
    ];
  }
}
