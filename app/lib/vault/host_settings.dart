import '../ssh/ssh_connector.dart' show TerminalCharset, defaultTerminalType;
import 'models.dart';
import 'own_sign_in.dart';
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
  Inherited<String>? telnetUsername;
  Inherited<String>? telnetPassword;
  Inherited<int>? telnetPort;
  Inherited<bool>? agentForwarding;
  Inherited<bool>? allowOldAlgorithms;
  Inherited<bool>? mosh;
  Inherited<String>? moshCommand;
  Inherited<String>? terminalType;
  Inherited<TerminalCharset>? charset;
  Inherited<bool>? backspaceIsCtrlH;
  Inherited<bool>? ownSignIn;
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
    telnetUsername = given(group.telnetUsername) ?? telnetUsername;
    telnetPassword = given(group.telnetPassword) ?? telnetPassword;
    telnetPort = given(group.telnetPort) ?? telnetPort;
    agentForwarding = given(group.agentForwarding) ?? agentForwarding;
    allowOldAlgorithms = given(group.allowOldAlgorithms) ?? allowOldAlgorithms;
    mosh = given(group.mosh) ?? mosh;
    moshCommand = given(group.moshCommand) ?? moshCommand;
    terminalType = given(group.terminalType) ?? terminalType;
    charset = given(group.charset) ?? charset;
    backspaceIsCtrlH = given(group.backspaceIsCtrlH) ?? backspaceIsCtrlH;
    ownSignIn = given(group.ownSignIn) ?? ownSignIn;
    env.addAll(group.env);
  }
}

Map<String, Object?> settingsStandingAlone(Vault vault, String path) {
  final all = GroupSettings.of(vault, path);
  bool givesSignIn(GroupEntry group) =>
      vault.entry<IdentityEntry>(group.identityId) != null ||
      (group.username ?? '').trim().isNotEmpty ||
      group.password != null ||
      group.keyId != null;
  final nearest = vault.groupChain(path).where(givesSignIn).firstOrNull;
  final identity = vault.entry<IdentityEntry>(nearest?.identityId);
  final jumps = all.jumpHostIds?.value ?? const <String>[];
  return {
    'identity_id': identity?.id,
    'username': identity == null ? all.username?.value : null,
    'password': identity == null ? all.password?.value : null,
    'key_id': identity == null ? all.keyId?.value : null,
    'port': all.port?.value,
    'startup_snippet_id': all.startupSnippetId?.value,
    'env': all.env,
    'jump_host_id': jumps.lastOrNull,
    'earlier_jump_host_ids': [...jumps.take(jumps.isEmpty ? 0 : jumps.length - 1)],
    'proxy_id': all.proxyId?.value,
    'terminal_theme': all.terminalTheme?.value,
    'terminal_font': all.terminalFont?.value,
    'terminal_font_size': all.terminalFontSize?.value,
    'telnet_username': all.telnetUsername?.value,
    'telnet_password': all.telnetPassword?.value,
    'telnet_port': all.telnetPort?.value,
    'agent_forwarding': all.agentForwarding?.value,
    'allow_old_algorithms': all.allowOldAlgorithms?.value,
    'mosh': all.mosh?.value,
    'mosh_command': all.moshCommand?.value,
    'terminal_type': all.terminalType?.value,
    'charset': all.charset?.value.name,
    'backspace_is_ctrl_h': all.backspaceIsCtrlH?.value,
    'own_sign_in': all.ownSignIn?.value,
  };
}

bool signsInAsTheUser(Vault vault, HostEntry host) =>
    vault is SharedVault &&
    host.isSsh &&
    (host.ownSignIn ?? GroupSettings.of(vault, host.group).ownSignIn?.value ?? false);

class SignIn {
  const SignIn({this.username = '', this.password, this.keyId});

  factory SignIn.of(Vault vault, HostEntry host) {
    if (host.isSerial) return const SignIn();
    if (host.isTelnet) {
      final group = GroupSettings.of(vault, host.group);
      return SignIn(
        username: host.username.trim().isEmpty ? group.telnetUsername?.value ?? '' : host.username,
        password: host.password ?? group.telnetPassword?.value,
      );
    }
    if (signsInAsTheUser(vault, host)) {
      return SignIn(
        username: host.username.trim().isEmpty
            ? GroupSettings.of(vault, host.group).username?.value ?? ''
            : host.username,
      );
    }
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

  bool get isLeftToTheUser => password == null && keyId == null;
}

IdentityEntry? identityUsedBy(Vault vault, HostEntry host) {
  if (!host.isSsh || signsInAsTheUser(vault, host)) return null;
  final own = vault.entry<IdentityEntry>(host.identityId);
  if (own != null) return own;
  if (host.password != null || (host.auth == HostAuth.key && host.keyId != null)) return null;
  for (final group in vault.groupChain(host.group)) {
    final identity = vault.entry<IdentityEntry>(group.identityId);
    if (identity != null || group.password != null || group.keyId != null) return identity;
  }
  return null;
}

int portOf(Vault vault, HostEntry host) {
  if (host.isSerial || host.ownPort || host.port != (host.isTelnet ? 23 : 22)) return host.port;
  final group = GroupSettings.of(vault, host.group);
  return (host.isTelnet ? group.telnetPort : group.port)?.value ?? host.port;
}

HostEntry withAddressInTheVault(Vault vault, HostEntry host) =>
    host.isSerial ? host : host.copyWith(username: SignIn.of(vault, host).username, port: portOf(vault, host));

HostEntry withInheritedAddress(Vault vault, HostEntry host) {
  final inVault = withAddressInTheVault(vault, host);
  return vault is SharedVault && signsInAsTheUser(vault, host)
      ? inVault.copyWith(username: OwnSignIn.of(vault, host).username)
      : inVault;
}

class SessionSettings {
  SessionSettings.of(Vault vault, HostEntry host) : this._(vault, host, GroupSettings.of(vault, host.group));

  SessionSettings._(Vault vault, HostEntry host, GroupSettings group)
    : agentForwarding = host.isSsh && (host.agentForwarding ?? group.agentForwarding?.value ?? false),
      allowOldAlgorithms = host.isSsh && (host.allowOldAlgorithms ?? group.allowOldAlgorithms?.value ?? false),
      mosh = host.isSsh && (host.mosh ?? ((group.mosh?.value ?? false) && isReachedDirectly(vault, host))),
      moshCommand = host.moshCommand ?? group.moshCommand?.value,
      terminalType = host.terminalType ?? group.terminalType?.value ?? usualTerminalType(vault),
      charset = host.charset ?? group.charset?.value ?? TerminalCharset.utf8,
      backspaceIsCtrlH = host.backspaceIsCtrlH ?? group.backspaceIsCtrlH?.value ?? false;

  final bool agentForwarding;
  final bool allowOldAlgorithms;
  final bool mosh;
  final String? moshCommand;
  final String terminalType;
  final TerminalCharset charset;
  final bool backspaceIsCtrlH;
}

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
      final ids = idsOf(vault, current);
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

  static List<String> idsOf(Vault vault, HostEntry host) {
    if (host.noJumpHost) return const [];
    if (host.jumpHostId != null) return host.jumpHostIds;
    final fromGroup = GroupSettings.of(vault, host.group).jumpHostIds?.value ?? const [];
    return fromGroup.takeWhile((id) => id != host.id).toList();
  }
}

bool isReachedDirectly(Vault vault, HostEntry host) {
  final route = JumpRoute.of(vault, host);
  return route.nearestFirst.isEmpty && route.brokenAt == null && ProxyChoice.of(vault, host).isNone;
}

bool isReachedThrough(Vault vault, HostEntry host, String? agentId) {
  final route = JumpRoute.of(vault, host);
  final first = ProxyChoice.of(vault, route.nearestFirst.lastOrNull ?? host);
  return route.brokenAt == null && !first.broken && first.relay?.agentId == agentId;
}

RelayEntry? agentOf(Vault vault, HostEntry host) =>
    ProxyChoice.of(vault, jumpChainOf(vault, host).lastOrNull ?? host).relay;

List<HostEntry> jumpChainOf(Vault vault, HostEntry host) => JumpRoute.of(vault, host).nearestFirst;

List<HostEntry> jumpCandidatesFor(Vault vault, String? hostId) => [
  for (final h in vault.hosts)
    if (h.isSsh && h.id != hostId && jumpChainOf(vault, h).every((j) => j.id != hostId)) h,
];

class ProxyChoice {
  const ProxyChoice({this.proxy, this.relay, this.broken = false});

  factory ProxyChoice.of(Vault vault, HostEntry host) {
    final id = host.noProxy ? null : host.proxyId ?? GroupSettings.of(vault, host.group).proxyId?.value;
    final proxy = vault.entry<ProxyEntry>(id);
    final relay = vault.entry<RelayEntry>(id);
    return ProxyChoice(proxy: proxy, relay: relay, broken: id != null && proxy == null && relay == null);
  }

  final ProxyEntry? proxy;
  final RelayEntry? relay;
  final bool broken;

  bool get isNone => proxy == null && relay == null && !broken;
}
