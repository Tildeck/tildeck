import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

class EntryUsers {
  factory EntryUsers.of(Vault vault, Set<String> ids, {Set<String> except = const {}}) {
    bool uses(VaultEntry entry, Iterable<String?> references) =>
        !except.contains(entry.id) && references.any(ids.contains);
    return EntryUsers._(
      hosts: [
        for (final h in vault.hosts)
          if (!ids.contains(h.id) &&
              uses(h, [
                ...h.jumpHostIds,
                h.proxyId,
                h.identityId,
                h.startupSnippetId,
                if (h.auth == HostAuth.key) h.keyId,
              ]))
            h.name,
        if (vault is PersonalVault)
          for (final shared in vault.sharedVaults)
            for (final h in shared.hosts)
              if (signsInAsTheUser(shared, h))
                if (vault.ownSignInFor(shared, h.id) case final own? when uses(own, [own.identityId, own.keyId]))
                  h.name,
      ],
      groups: [
        for (final g in vault.groups)
          if (uses(g, [...g.jumpHostIds, g.proxyId, g.identityId, g.keyId, g.startupSnippetId])) g.name,
      ],
      identities: [
        for (final i in vault.identities)
          if (uses(i, [i.keyId])) i.name,
      ],
      forwards: [
        for (final f in vault.forwards)
          if (uses(f, [f.hostId])) f.name,
      ],
    );
  }

  factory EntryUsers.inAll(Iterable<EntryUsers> parts) => EntryUsers._(
    hosts: [for (final part in parts) ...part.hosts],
    groups: [for (final part in parts) ...part.groups],
    identities: [for (final part in parts) ...part.identities],
    forwards: [for (final part in parts) ...part.forwards],
  );

  const EntryUsers._({required this.hosts, required this.groups, required this.identities, required this.forwards});

  final List<String> hosts;
  final List<String> groups;
  final List<String> identities;
  final List<String> forwards;

  List<List<String>> get named => [hosts, groups, identities, forwards];

  bool get isEmpty => named.every((names) => names.isEmpty);
}
