import 'models.dart';
import 'vault.dart';

List<String> namesUsing(Vault vault, Set<String> ids) {
  bool used(Iterable<String?> references) => references.any(ids.contains);
  return [
    for (final h in vault.hosts)
      if (!ids.contains(h.id) &&
          used([...h.jumpHostIds, h.proxyId, h.identityId, h.startupSnippetId, if (h.auth == HostAuth.key) h.keyId]))
        h.name,
    for (final g in vault.groups)
      if (used([...g.jumpHostIds, g.proxyId, g.identityId, g.keyId, g.startupSnippetId])) g.name,
    for (final i in vault.identities)
      if (used([i.keyId])) i.name,
    for (final f in vault.forwards)
      if (used([f.hostId])) f.name,
  ];
}
