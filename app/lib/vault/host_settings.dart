import '../ssh/ssh_connector.dart' show defaultTerminalType;
import 'models.dart';
import 'vault.dart';

class Inherited<T> {
  const Inherited(this.value, {required this.group, this.identity});

  final T value;
  final String group;
  final String? identity;
}

class GroupSettings {
  GroupSettings._();

  factory GroupSettings.of(Vault vault, String path) {
    final settings = GroupSettings._();
    for (final group in vault.groupChain(path).reversed) {
      settings._apply(vault, group);
    }
    return settings;
  }

  Inherited<String>? username;
  Inherited<String>? password;
  Inherited<String>? keyId;
  Inherited<int>? port;
  Inherited<String>? startupSnippetId;
  Inherited<List<String>>? jumpHostIds;
  Inherited<String>? proxyId;
  Inherited<String>? terminalTheme;
  Inherited<String>? terminalFont;
  Inherited<double>? terminalFontSize;
  final env = <String, String>{};

  void _apply(Vault vault, GroupEntry group) {
    Inherited<T>? given<T>(T? value, {String? identity}) =>
        value == null ? null : Inherited(value, group: group.name, identity: identity);

    final identity = vault.entry<IdentityEntry>(group.identityId);
    if (identity != null) {
      username = given(identity.username, identity: identity.name);
      password = given(identity.password, identity: identity.name);
      keyId = given(identity.keyId, identity: identity.name);
    } else {
      if ((group.username ?? '').trim().isNotEmpty) username = given(group.username);
      if (group.password != null || group.keyId != null) {
        password = given(group.password);
        keyId = given(group.keyId);
      }
    }
    port = given(group.port) ?? port;
    startupSnippetId = given(group.startupSnippetId) ?? startupSnippetId;
    if (group.jumpHostId != null) jumpHostIds = given(group.jumpHostIds);
    proxyId = given(group.proxyId) ?? proxyId;
    terminalTheme = given(group.terminalTheme) ?? terminalTheme;
    terminalFont = given(group.terminalFont) ?? terminalFont;
    terminalFontSize = given(group.terminalFontSize) ?? terminalFontSize;
    env.addAll(group.env);
  }
}

class SignIn {
  const SignIn({this.username = '', this.password, this.keyId});

  factory SignIn.of(Vault vault, HostEntry host) {
    final identity = vault.entry<IdentityEntry>(host.identityId);
    if (identity != null) {
      return SignIn(username: identity.username, password: identity.password, keyId: identity.keyId);
    }
    final group = GroupSettings.of(vault, host.group);
    final ownKeyId = host.auth == HostAuth.key ? host.keyId : null;
    final hasOwnCredentials = host.password != null || ownKeyId != null;
    return SignIn(
      username: host.username.trim().isEmpty ? group.username?.value ?? '' : host.username,
      password: hasOwnCredentials ? host.password : group.password?.value,
      keyId: hasOwnCredentials ? ownKeyId : group.keyId?.value,
    );
  }

  final String username;
  final String? password;
  final String? keyId;
}

IdentityEntry? identityUsedBy(Vault vault, HostEntry host) {
  final own = vault.entry<IdentityEntry>(host.identityId);
  if (own != null) return own;
  if (host.password != null || (host.auth == HostAuth.key && host.keyId != null)) return null;
  for (final group in vault.groupChain(host.group)) {
    final identity = vault.entry<IdentityEntry>(group.identityId);
    if (identity != null || group.password != null || group.keyId != null) return identity;
  }
  return null;
}

int portOf(Vault vault, HostEntry host) => host.isSsh && host.port == 22 && !host.ownPort
    ? GroupSettings.of(vault, host.group).port?.value ?? host.port
    : host.port;

HostEntry withInheritedAddress(Vault vault, HostEntry host) =>
    host.isSsh ? host.copyWith(username: SignIn.of(vault, host).username, port: portOf(vault, host)) : host;

String? startupSnippetIdOf(Vault vault, HostEntry host) =>
    host.noStartupSnippet ? null : host.startupSnippetId ?? GroupSettings.of(vault, host.group).startupSnippetId?.value;

String? terminalThemeOf(Vault vault, HostEntry host) =>
    host.terminalTheme ?? GroupSettings.of(vault, host.group).terminalTheme?.value;

String? terminalFontOf(Vault vault, HostEntry host) =>
    host.terminalFont ?? GroupSettings.of(vault, host.group).terminalFont?.value;

double? terminalFontSizeOf(Vault vault, HostEntry host) =>
    host.terminalFontSize ?? GroupSettings.of(vault, host.group).terminalFontSize?.value;

String usualTerminalType(Vault vault) => switch (vault.preferences.terminalType) {
  null || '' => defaultTerminalType,
  final chosen => chosen,
};

class JumpRoute {
  const JumpRoute(this.nearestFirst, {this.brokenAt});

  factory JumpRoute.of(Vault vault, HostEntry host) {
    final hops = <HostEntry>[];
    if (host.isSerial) return JumpRoute(hops);
    final seen = {host.id};
    var current = host;
    while (true) {
      final ids = _jumpHostIdsOf(vault, current);
      if (ids.isEmpty) return JumpRoute(hops);
      for (final id in ids.reversed) {
        final next = vault.entry<HostEntry>(id);
        if (next == null || !next.isSsh) return JumpRoute(hops, brokenAt: current);
        if (!seen.add(id)) return JumpRoute(hops);
        hops.add(next);
      }
      current = hops.last;
    }
  }

  final List<HostEntry> nearestFirst;
  final HostEntry? brokenAt;

  static List<String> _jumpHostIdsOf(Vault vault, HostEntry host) {
    if (host.noJumpHost) return const [];
    if (host.jumpHostId != null) return host.jumpHostIds;
    final fromGroup = GroupSettings.of(vault, host.group).jumpHostIds?.value ?? const [];
    return fromGroup.takeWhile((id) => id != host.id).toList();
  }
}

List<HostEntry> jumpChainOf(Vault vault, HostEntry host) => JumpRoute.of(vault, host).nearestFirst;

List<HostEntry> jumpCandidatesFor(Vault vault, String? hostId) => [
  for (final h in vault.hosts)
    if (h.isSsh && h.id != hostId && jumpChainOf(vault, h).every((j) => j.id != hostId)) h,
];

class ProxyChoice {
  const ProxyChoice(this.proxy, {this.broken = false});

  factory ProxyChoice.of(Vault vault, HostEntry host) {
    final id = host.noProxy ? null : host.proxyId ?? GroupSettings.of(vault, host.group).proxyId?.value;
    final proxy = vault.entry<ProxyEntry>(id);
    return ProxyChoice(proxy, broken: id != null && proxy == null);
  }

  final ProxyEntry? proxy;
  final bool broken;
}
