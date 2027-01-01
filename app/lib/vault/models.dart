import 'package:flutter/foundation.dart' show listEquals, mapEquals, setEquals;

import '../cloud/host_ids.dart';
import '../database/database_kind.dart';
import '../ssh/containers.dart' show ServerContainer;
import '../ssh/host_os.dart';
import '../ssh/known_hosts.dart' show KnownHost;
import '../ssh/proxy.dart';
import '../ssh/serial_settings.dart';
import '../ssh/ssh_connector.dart' show ConnectionProtocol, TerminalCharset, defaultBaudRate;
import '../terminal/log_note.dart';
import '../teams/team_crypto.dart' show PublicMemberKeys;
import '../terminal/pane_tree.dart';

part 'cloud_link.dart';
part 'session_log_entry.dart';
part 'team_entries.dart';

/// What the vault stores. Each entry is one encrypted record; the record type
/// is inside the ciphertext, so storage (and later the sync server) cannot
/// tell hosts from keys.
sealed class VaultEntry {
  const VaultEntry({required this.id});

  final String id;

  String get type;
  Map<String, Object?> dataJson();

  static final _newerFields = Expando<Map<String, Object?>>();

  Map<String, Object?> get newerFields => _newerFields[this] ?? const {};

  VaultEntry changedBy(Map<String, Object?> changes) => fromJson(id, type, {...newerFields, ...dataJson(), ...changes});

  static const currentSchema = 1;

  static VaultEntry fromJson(String id, String type, Map<String, dynamic> data, {int schema = currentSchema}) {
    if (schema <= currentSchema) {
      try {
        final known = _known(id, type, data);
        if (known != null) return known.._rememberNewerFieldsIn(data);
      } catch (_) {
        return UnknownEntry(id: id, type: type, data: data);
      }
    }
    return UnknownEntry(id: id, type: type, data: data, schema: schema);
  }

  void _rememberNewerFieldsIn(Map<String, dynamic> data) {
    final known = dataJson();
    final newer = {
      for (final MapEntry(:key, :value) in data.entries)
        if (value != null && !known.containsKey(key) && !known.containsKey('own_$key')) key: value,
    };
    if (newer.isNotEmpty) _newerFields[this] = newer;
  }

  static VaultEntry? _known(String id, String type, Map<String, dynamic> data) => switch (type) {
    HostEntry.recordType => HostEntry.fromJson(id, data),
    KeyEntry.recordType => KeyEntry.fromJson(id, data),
    KnownHostEntry.recordType => KnownHostEntry.fromJson(id, data),
    SnippetEntry.recordType => SnippetEntry.fromJson(id, data),
    GroupEntry.recordType => GroupEntry.fromJson(id, data),
    PreferencesEntry.recordType => PreferencesEntry.fromJson(id, data),
    FoldedGroupsEntry.recordType => FoldedGroupsEntry.fromJson(id, data),
    AppSettingEntry.recordType => AppSettingEntry.fromJson(id, data),
    ConnectionLogEntry.recordType => ConnectionLogEntry.fromJson(id, data),
    PortForwardEntry.recordType => PortForwardEntry.fromJson(id, data),
    DatabaseEntry.recordType => DatabaseEntry.fromJson(id, data),
    ProxyEntry.recordType => ProxyEntry.fromJson(id, data),
    RelayEntry.recordType => RelayEntry.fromJson(id, data),
    IdentityEntry.recordType => IdentityEntry.fromJson(id, data),
    WorkspaceEntry.recordType => WorkspaceEntry.fromJson(id, data),
    SnippetFolderEntry.recordType => SnippetFolderEntry.fromJson(id, data),
    CommandHistoryEntry.recordType => CommandHistoryEntry.fromJson(id, data),
    FavoriteFolderEntry.recordType => FavoriteFolderEntry.fromJson(id, data),
    CloudLinkEntry.recordType => CloudLinkEntry.fromJson(id, data),
    CloudRefreshEntry.recordType => CloudRefreshEntry.fromJson(id, data),
    SessionLogEntry.recordType => SessionLogEntry.fromJson(id, data),
    SharedVaultNameEntry.recordType => SharedVaultNameEntry.fromJson(id, data),
    JoinedTeamEntry.recordType => JoinedTeamEntry.fromJson(id, data),
    TeamContactEntry.recordType => TeamContactEntry.fromJson(id, data),
    ReaderKnownHostEntry.recordType => ReaderKnownHostEntry.fromJson(id, data),
    OwnKeyForSharedHostEntry.recordType => OwnKeyForSharedHostEntry.fromJson(id, data),
    OwnSignInForSharedHostEntry.recordType => OwnSignInForSharedHostEntry.fromJson(id, data),
    _ => null,
  };
}

class UnknownEntry extends VaultEntry {
  const UnknownEntry({
    required super.id,
    required this.type,
    required this.data,
    this.schema = VaultEntry.currentSchema,
  });

  @override
  final String type;
  final Map<String, dynamic> data;
  final int schema;

  @override
  Map<String, Object?> dataJson() => data;
}

enum HostAuth { password, key }

class TelnetAccess {
  const TelnetAccess({this.port = 23, this.ownPort = false, this.username = '', this.password});

  final int port;
  final bool ownPort;
  final String username;
  final String? password;

  Map<String, Object?> toJson() => {'port': port, 'own_port': ownPort, 'username': username, 'password': password};

  static TelnetAccess fromJson(Map<String, dynamic> d) => TelnetAccess(
    port: d['port'] as int? ?? 23,
    ownPort: d['own_port'] as bool? ?? false,
    username: d['username'] as String? ?? '',
    password: d['password'] as String?,
  );
}

/// A colour the user can give a host, to tell it apart at a glance.
enum HostTint { teal, blue, green, amber, orange, red, pink, slate }

/// A saved server. Its group is a name; hosts with the same group name are
/// listed together.
class HostEntry extends VaultEntry {
  const HostEntry({
    required super.id,
    required this.name,
    this.group = '',
    required this.host,
    this.port = 22,
    this.ownPort = false,
    required this.username,
    this.auth = HostAuth.password,
    String? password,
    String? keyId,
    this.startupSnippetId,
    this.tags = const [],
    this.env = const {},
    this.jumpHostId,
    this.earlierJumpHostIds = const [],
    this.noJumpHost = false,
    this.agentForwarding,
    this.proxyId,
    this.noProxy = false,
    this.noStartupSnippet = false,
    this.protocol = ConnectionProtocol.ssh,
    this.telnet,
    this.opensWithTelnet = false,
    String? identityId,
    this.notes = '',
    this.terminalType,
    this.charset,
    this.backspaceIsCtrlH,
    this.os,
    this.tint,
    this.terminalTheme,
    this.terminalFont,
    this.terminalFontSize,
    this.createdAt,
    this.allowOldAlgorithms,
    this.cloud,
    this.mosh,
    this.moshCommand,
    this.serial = SerialSettings.usual,
    this.ownSignIn,
  }) : password = ownSignIn == true && protocol == ConnectionProtocol.ssh ? null : password,
       keyId = ownSignIn == true && protocol == ConnectionProtocol.ssh ? null : keyId,
       identityId = ownSignIn == true && protocol == ConnectionProtocol.ssh ? null : identityId;

  static const recordType = 'host';

  final String name;
  final String group;
  final String host;
  final int port;

  final bool ownPort;

  final String username;
  final HostAuth auth;

  /// Saved only when the user chooses to; otherwise asked at connect time.
  final String? password;

  /// A [KeyEntry] id, for key authentication.
  final String? keyId;

  /// A [SnippetEntry] id, run in the shell as soon as the session opens.
  final String? startupSnippetId;

  /// Free labels for finding hosts.
  final List<String> tags;

  /// Environment variables sent when the session opens (the server accepts
  /// only those its AcceptEnv allows).
  final Map<String, String> env;

  final String? jumpHostId;

  final List<String> earlierJumpHostIds;

  List<String> get jumpHostIds => jumpHostId == null ? const [] : [...earlierJumpHostIds, jumpHostId!];

  final bool noJumpHost;

  /// Lets the server use the vault's keys while connected (like ssh -A),
  /// for signing in from it onward. The keys never leave this device.
  final bool? agentForwarding;

  /// A [ProxyEntry] id: the proxy this host is reached through when it
  /// connects directly (not through a jump host).
  final String? proxyId;

  final bool noProxy;

  final bool noStartupSnippet;

  /// SSH, or Telnet for devices that have nothing else.
  final ConnectionProtocol protocol;

  final TelnetAccess? telnet;

  final bool opensWithTelnet;

  /// The [IdentityEntry] to sign in as; then the host's own username and
  /// credentials are not used.
  final String? identityId;

  /// Free text: what the server is for, who to ask, how to reach it.
  final String notes;

  /// The terminal type to announce (TERM); null is the default.
  final String? terminalType;
  final TerminalCharset? charset;
  final bool? backspaceIsCtrlH;

  /// The system it runs, for its icon; null until detected or chosen.
  final HostOs? os;

  /// A colour the user gave it, to tell it apart at a glance.
  final HostTint? tint;
  final String? terminalTheme;
  final String? terminalFont;
  final double? terminalFontSize;

  final DateTime? createdAt;

  final bool? allowOldAlgorithms;

  final bool? ownSignIn;

  final CloudOrigin? cloud;

  ConnectionProtocol get opensWith => telnet != null && opensWithTelnet ? ConnectionProtocol.telnet : protocol;

  HostEntry get overTelnet => switch (telnet) {
    null => this,
    final access => copyWith(
      protocol: ConnectionProtocol.telnet,
      port: access.port,
      ownPort: access.ownPort,
      username: access.username,
      password: () => access.password,
      auth: HostAuth.password,
    ),
  };

  HostEntry copyWith({
    String? id,
    String? name,
    String? group,
    String? host,
    int? port,
    bool? ownPort,
    String? username,
    HostAuth? auth,
    String? Function()? password,
    String? Function()? keyId,
    String? Function()? identityId,
    List<String>? jumpHostIds,
    ConnectionProtocol? protocol,
    List<String>? tags,
    DateTime? createdAt,
    CloudOrigin? Function()? cloud,
    bool? Function()? ownSignIn,
  }) => fromJson(id ?? this.id, {
    ...dataJson(),
    'name': ?name,
    'group': ?group,
    'host': ?host,
    'port': ?port,
    'own_port': ?ownPort,
    'username': ?username,
    'auth': ?auth?.name,
    if (password != null) 'password': password(),
    if (keyId != null) 'key_id': keyId(),
    if (identityId != null) 'identity_id': identityId(),
    if (jumpHostIds != null) ...{
      'jump_host_id': jumpHostIds.lastOrNull,
      'earlier_jump_host_ids': jumpHostIds.isEmpty ? const <String>[] : jumpHostIds.sublist(0, jumpHostIds.length - 1),
    },
    'protocol': ?protocol?.name,
    if (ownSignIn != null) 'own_sign_in': ownSignIn(),
    'tags': ?tags,
    'created_at': ?createdAt?.toUtc().toIso8601String(),
    if (cloud != null) 'cloud': cloud()?.toJson() else if (id != null && id != this.id) 'cloud': null,
  });
  final bool? mosh;

  final String? moshCommand;

  final SerialSettings serial;

  bool get isTelnet => protocol == ConnectionProtocol.telnet;
  bool get isSerial => protocol == ConnectionProtocol.serial;

  /// Sign-in, keys, jump hosts, forwarding and files are SSH's alone.
  bool get isSsh => protocol == ConnectionProtocol.ssh;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'name': name,
    'group': group,
    'host': host,
    'port': port,
    'own_port': ownPort,
    'username': username,
    'auth': auth.name,
    'password': password,
    'key_id': keyId,
    'startup_snippet_id': startupSnippetId,
    'tags': tags,
    'env': env,
    'jump_host_id': jumpHostId,
    'earlier_jump_host_ids': earlierJumpHostIds,
    'no_jump_host': noJumpHost,
    'own_agent_forwarding': agentForwarding,
    'proxy_id': proxyId,
    'no_proxy': noProxy,
    'no_startup_snippet': noStartupSnippet,
    'protocol': protocol.name,
    'telnet': telnet?.toJson(),
    'opens_with_telnet': opensWithTelnet,
    'identity_id': identityId,
    'notes': notes,
    'terminal_type': terminalType,
    'own_charset': charset?.name,
    'own_backspace_is_ctrl_h': backspaceIsCtrlH,
    'os': os?.name,
    'tint': tint?.name,
    'terminal_theme': terminalTheme,
    'terminal_font': terminalFont,
    'terminal_font_size': terminalFontSize,
    'created_at': createdAt?.toUtc().toIso8601String(),
    'own_allow_old_algorithms': allowOldAlgorithms,
    'cloud': cloud?.toJson(),
    'own_mosh': mosh,
    'mosh_command': moshCommand,
    'serial': serial.toJson(),
    'own_sign_in': ownSignIn,
  };

  static HostEntry fromJson(String id, Map<String, dynamic> d) => HostEntry(
    id: id,
    name: d['name'] as String,
    group: d['group'] as String? ?? '',
    host: d['host'] as String,
    port: d['port'] as int? ?? 22,
    ownPort: d['own_port'] as bool? ?? false,
    username: d['username'] as String,
    auth: HostAuth.values.byName(d['auth'] as String? ?? 'password'),
    password: d['password'] as String?,
    keyId: d['key_id'] as String?,
    startupSnippetId: d['startup_snippet_id'] as String?,
    tags: [...?(d['tags'] as List?)?.cast<String>()],
    env: {...?(d['env'] as Map?)?.cast<String, String>()},
    jumpHostId: d['jump_host_id'] as String?,
    earlierJumpHostIds: [...?(d['earlier_jump_host_ids'] as List?)?.cast<String>()],
    noJumpHost: d['no_jump_host'] as bool? ?? false,
    agentForwarding: _ownSwitch(d, 'agent_forwarding'),
    proxyId: d['proxy_id'] as String?,
    noProxy: d['no_proxy'] as bool? ?? false,
    noStartupSnippet: d['no_startup_snippet'] as bool? ?? false,
    telnet: d['telnet'] == null ? null : TelnetAccess.fromJson((d['telnet'] as Map).cast<String, dynamic>()),
    opensWithTelnet: d['opens_with_telnet'] as bool? ?? false,
    protocol: ConnectionProtocol.values.byName(d['protocol'] as String? ?? 'ssh'),
    identityId: d['identity_id'] as String?,
    notes: d['notes'] as String? ?? '',
    terminalType: d['terminal_type'] as String?,
    charset: d.containsKey('own_charset') ? _charsets[d['own_charset']] : _unlessUsual(_charsets[d['charset']]),
    backspaceIsCtrlH: _ownSwitch(d, 'backspace_is_ctrl_h'),
    os: HostOs.values.asNameMap()[d['os']],
    tint: HostTint.values.asNameMap()[d['tint']],
    terminalTheme: d['terminal_theme'] as String?,
    terminalFont: d['terminal_font'] as String?,
    terminalFontSize: (d['terminal_font_size'] as num?)?.toDouble(),
    createdAt: DateTime.tryParse(d['created_at'] as String? ?? ''),
    allowOldAlgorithms: _ownSwitch(d, 'allow_old_algorithms'),
    cloud: CloudOrigin.fromJson((d['cloud'] as Map?)?.cast<String, dynamic>()),
    mosh: _ownSwitch(d, 'mosh'),
    moshCommand: d['mosh_command'] as String?,
    serial: SerialSettings.fromJson((d['serial'] as Map?)?.cast<String, dynamic>()),
    ownSignIn: d['own_sign_in'] as bool?,
  );

  static final _charsets = TerminalCharset.values.asNameMap();

  static TerminalCharset? _unlessUsual(TerminalCharset? charset) => charset == TerminalCharset.utf8 ? null : charset;

  static bool? _ownSwitch(Map<String, dynamic> d, String setting) =>
      d.containsKey('own_$setting') ? d['own_$setting'] as bool? : (d[setting] == true ? true : null);

  String get label {
    if (isSerial) return port == defaultBaudRate ? host : '$host $port';
    final address = port == (isTelnet ? 23 : 22) ? host : '$host:$port';
    return username.isEmpty ? address : '$username@$address';
  }
}

class DeviceKey {
  const DeviceKey({required this.id, required this.device});

  final String id;
  final String device;

  Map<String, Object?> toJson() => {'id': id, 'device': device};

  static DeviceKey fromJson(Map<String, dynamic> json) =>
      DeviceKey(id: json['id'] as String, device: json['device'] as String);
}

class KeyEntry extends VaultEntry {
  const KeyEntry({
    required super.id,
    required this.name,
    this.privateKey,
    this.deviceKey,
    this.passphrase,
    this.keyType,
    this.fingerprint,
    this.publicKey,
    this.certificate,
  });

  static const recordType = 'key';

  final String name;
  final String? privateKey;
  final DeviceKey? deviceKey;
  final String? passphrase;

  /// Read from the private key when it is saved, so the list need not
  /// decrypt it again; null for a key saved before they were kept.
  final String? keyType;
  final String? fingerprint;

  /// The line for authorized_keys.
  final String? publicKey;

  /// An OpenSSH certificate for this key (the -cert.pub line), signed by a
  /// certificate authority the servers trust; offered before the bare key.
  final String? certificate;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'name': name,
    'private_key': privateKey,
    'device_key': ?deviceKey?.toJson(),
    'passphrase': passphrase,
    'key_type': keyType,
    'fingerprint': fingerprint,
    'public_key': publicKey,
    'certificate': certificate,
  };

  static KeyEntry fromJson(String id, Map<String, dynamic> d) {
    final key = KeyEntry(
      id: id,
      name: d['name'] as String,
      privateKey: d['private_key'] as String?,
      deviceKey: switch (d['device_key']) {
        final Map<String, dynamic> json => DeviceKey.fromJson(json),
        _ => null,
      },
      passphrase: d['passphrase'] as String?,
      keyType: d['key_type'] as String?,
      fingerprint: d['fingerprint'] as String?,
      publicKey: d['public_key'] as String?,
      certificate: d['certificate'] as String?,
    );
    final usable = key.deviceKey == null
        ? key.privateKey != null
        : key.keyType != null && key.fingerprint != null && key.publicKey != null;
    if (!usable) throw const FormatException('key');
    return key;
  }
}

/// A server key the user trusted, for one host and port.
class KnownHostEntry extends VaultEntry {
  const KnownHostEntry({
    required super.id,
    required this.host,
    required this.port,
    required this.keyType,
    required this.fingerprint,
  });

  static const recordType = 'known_host';

  static String nameAt(String address, String agentId) => '$address/$agentId';

  final String host;
  final int port;
  final String keyType;
  final String fingerprint;

  String get address => host.split('/').first;
  String? get agentId => host.contains('/') ? host.split('/').last : null;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'host': host, 'port': port, 'key_type': keyType, 'fingerprint': fingerprint};

  static KnownHostEntry fromJson(String id, Map<String, dynamic> d) => KnownHostEntry(
    id: id,
    host: d['host'] as String,
    port: d['port'] as int,
    keyType: d['key_type'] as String,
    fingerprint: d['fingerprint'] as String,
  );
}

/// A saved command or script: run in an open session, on several hosts at
/// once, or when a host's session starts.
class SnippetEntry extends VaultEntry {
  const SnippetEntry({
    required super.id,
    required this.name,
    required this.command,
    this.folder = '',
    this.targets = const [],
  });

  static const recordType = 'snippet';

  final String name;

  /// A folder to list it in; empty is none.
  final String folder;

  /// One or more lines, sent to the shell as typed, each followed by Enter.
  final String command;

  final List<String> targets;

  SnippetEntry copyWith({String? name, String? command, String? folder, List<String>? targets}) => SnippetEntry(
    id: id,
    name: name ?? this.name,
    command: command ?? this.command,
    folder: folder ?? this.folder,
    targets: targets ?? this.targets,
  );

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'name': name, 'command': command, 'folder': folder, 'targets': targets};

  static SnippetEntry fromJson(String id, Map<String, dynamic> d) => SnippetEntry(
    id: id,
    name: d['name'] as String,
    command: d['command'] as String,
    folder: (d['folder'] as String? ?? '').trim(),
    targets: [...?(d['targets'] as List?)?.cast<String>()],
  );
}

class SnippetFolderEntry extends VaultEntry {
  const SnippetFolderEntry({required super.id, required this.name});

  static const recordType = 'snippet_folder';

  final String name;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'name': name};

  static SnippetFolderEntry fromJson(String id, Map<String, dynamic> d) =>
      SnippetFolderEntry(id: id, name: (d['name'] as String).trim());
}

typedef RanCommand = ({String command, int at});

class CommandHistoryEntry extends VaultEntry {
  const CommandHistoryEntry({required super.id, required this.hostId, required this.device, required this.commands});

  static const recordType = 'command_history';

  final String hostId;

  final String device;
  final List<RanCommand> commands;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'host_id': hostId,
    'device': device,
    'commands': [
      for (final c in commands) {'command': c.command, 'at': c.at},
    ],
  };

  static CommandHistoryEntry fromJson(String id, Map<String, dynamic> d) => CommandHistoryEntry(
    id: id,
    hostId: d['host_id'] as String,
    device: d['device'] as String,
    commands: [
      for (final c in (d['commands'] as List).cast<Map<String, dynamic>>())
        (command: c['command'] as String, at: c['at'] as int),
    ],
  );
}

class WorkspaceEntry extends VaultEntry {
  const WorkspaceEntry({
    required super.id,
    required this.name,
    required this.hostIds,
    this.tabNames = const [],
    this.folders = const [],
    this.commands = const [],
    this.splitTabs = const [],
    this.layout,
    this.focusMode = false,
  });

  static const recordType = 'workspace';
  static const _localShellMark = 'local:';

  static String idOfLocalShell(String shell) => '$_localShellMark$shell';

  static String? localShellOf(String hostId) =>
      hostId.startsWith(_localShellMark) ? hostId.substring(_localShellMark.length) : null;

  final String name;
  final List<String> hostIds;
  final List<String?> tabNames;
  final List<String?> folders;
  final List<String?> commands;
  final List<int> splitTabs;
  final PaneNode<int>? layout;
  final bool focusMode;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'name': name,
    'host_ids': hostIds,
    'tab_names': tabNames,
    if (folders.any((folder) => folder != null)) 'folders': folders,
    if (commands.any((command) => command != null)) 'commands': commands,
    'split_tabs': splitTabs,
    'layout': layout?.toJson((pane) => pane),
    'focus_mode': focusMode,
  };

  static WorkspaceEntry fromJson(String id, Map<String, dynamic> d) {
    final hostIds = [...?(d['host_ids'] as List?)?.cast<String>()];
    final layout = PaneNode.fromJson(d['layout']);
    final panes = layout?.panes ?? const [];
    final fits =
        panes.length <= PaneNode.most &&
        panes.toSet().length == panes.length &&
        panes.every((pane) => pane >= 0 && pane < hostIds.length);
    return WorkspaceEntry(
      id: id,
      name: d['name'] as String,
      hostIds: hostIds,
      tabNames: [...?(d['tab_names'] as List?)?.cast<String?>()],
      folders: [...?(d['folders'] as List?)?.cast<String?>()],
      commands: [...?(d['commands'] as List?)?.cast<String?>()],
      splitTabs: [...?(d['split_tabs'] as List?)?.cast<int>()],
      layout: fits ? layout : null,
      focusMode: d['focus_mode'] == true,
    );
  }
}

class FavoriteFolderEntry extends VaultEntry {
  const FavoriteFolderEntry({required super.id, required this.server, required this.path});

  static const recordType = 'favorite_folder';

  final String server;
  final String path;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'server': server, 'path': path};

  static FavoriteFolderEntry fromJson(String id, Map<String, dynamic> d) =>
      FavoriteFolderEntry(id: id, server: d['server'] as String, path: d['path'] as String);
}

/// Settings shared by every host in a group (hosts name their group). A
/// host's own value wins; an empty one takes the group's.
class GroupEntry extends VaultEntry {
  const GroupEntry({
    required super.id,
    required this.name,
    this.username,
    this.password,
    this.port,
    this.keyId,
    this.startupSnippetId,
    this.env = const {},
    this.jumpHostId,
    this.earlierJumpHostIds = const [],
    this.proxyId,
    this.identityId,
    this.terminalTheme,
    this.terminalFont,
    this.terminalFontSize,
    this.telnetUsername,
    this.telnetPassword,
    this.telnetPort,
    this.agentForwarding,
    this.allowOldAlgorithms,
    this.mosh,
    this.moshCommand,
    this.terminalType,
    this.charset,
    this.backspaceIsCtrlH,
    this.ownSignIn,
  });

  static const recordType = 'group';

  final String name;
  final String? username;
  final String? password;

  final int? port;

  final String? keyId;
  final String? startupSnippetId;
  final Map<String, String> env;

  /// The host the group's hosts connect through, unless they choose one.
  final String? jumpHostId;

  final List<String> earlierJumpHostIds;

  List<String> get jumpHostIds => jumpHostId == null ? const [] : [...earlierJumpHostIds, jumpHostId!];

  /// The proxy for the group's hosts, unless they choose one.
  final String? proxyId;

  /// The [IdentityEntry] the group's hosts sign in as, unless they choose
  /// their own.
  final String? identityId;
  final String? terminalTheme;
  final String? terminalFont;
  final double? terminalFontSize;
  final String? telnetUsername;
  final String? telnetPassword;
  final int? telnetPort;
  final bool? agentForwarding;
  final bool? allowOldAlgorithms;
  final bool? mosh;
  final String? moshCommand;
  final String? terminalType;
  final TerminalCharset? charset;
  final bool? backspaceIsCtrlH;
  final bool? ownSignIn;

  bool get hasSettings =>
      (username ?? '').isNotEmpty ||
      password != null ||
      port != null ||
      keyId != null ||
      startupSnippetId != null ||
      env.isNotEmpty ||
      jumpHostId != null ||
      proxyId != null ||
      identityId != null ||
      terminalTheme != null ||
      terminalFont != null ||
      terminalFontSize != null ||
      telnetUsername != null ||
      telnetPassword != null ||
      telnetPort != null ||
      agentForwarding != null ||
      allowOldAlgorithms != null ||
      mosh != null ||
      moshCommand != null ||
      terminalType != null ||
      charset != null ||
      backspaceIsCtrlH != null ||
      ownSignIn != null;

  bool get isOnlyAName => !hasSettings && newerFields.isEmpty;

  GroupEntry renamed(String name) => changedBy({'name': name}) as GroupEntry;

  GroupEntry withUsername(String? username) => changedBy({'username': username}) as GroupEntry;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'name': name,
    'username': username,
    'password': password,
    'port': port,
    'key_id': keyId,
    'startup_snippet_id': startupSnippetId,
    'env': env,
    'jump_host_id': jumpHostId,
    'earlier_jump_host_ids': earlierJumpHostIds,
    'proxy_id': proxyId,
    'identity_id': identityId,
    'terminal_theme': terminalTheme,
    'terminal_font': terminalFont,
    'terminal_font_size': terminalFontSize,
    'telnet_username': telnetUsername,
    'telnet_password': telnetPassword,
    'telnet_port': telnetPort,
    'agent_forwarding': agentForwarding,
    'allow_old_algorithms': allowOldAlgorithms,
    'mosh': mosh,
    'mosh_command': moshCommand,
    'terminal_type': terminalType,
    'charset': charset?.name,
    'backspace_is_ctrl_h': backspaceIsCtrlH,
    'own_sign_in': ownSignIn,
  };

  static GroupEntry fromJson(String id, Map<String, dynamic> d) => GroupEntry(
    id: id,
    name: d['name'] as String,
    username: d['username'] as String?,
    password: d['password'] as String?,
    port: d['port'] as int?,
    keyId: d['key_id'] as String?,
    startupSnippetId: d['startup_snippet_id'] as String?,
    env: {...?(d['env'] as Map?)?.cast<String, String>()},
    jumpHostId: d['jump_host_id'] as String?,
    earlierJumpHostIds: [...?(d['earlier_jump_host_ids'] as List?)?.cast<String>()],
    proxyId: d['proxy_id'] as String?,
    identityId: d['identity_id'] as String?,
    terminalTheme: d['terminal_theme'] as String?,
    terminalFont: d['terminal_font'] as String?,
    terminalFontSize: (d['terminal_font_size'] as num?)?.toDouble(),
    telnetUsername: d['telnet_username'] as String?,
    telnetPassword: d['telnet_password'] as String?,
    telnetPort: d['telnet_port'] as int?,
    agentForwarding: d['agent_forwarding'] as bool?,
    allowOldAlgorithms: d['allow_old_algorithms'] as bool?,
    mosh: d['mosh'] as bool?,
    moshCommand: d['mosh_command'] as String?,
    terminalType: d['terminal_type'] as String?,
    charset: TerminalCharset.values.asNameMap()[d['charset']],
    backspaceIsCtrlH: d['backspace_is_ctrl_h'] as bool?,
    ownSignIn: d['own_sign_in'] as bool?,
  );
}

/// Who to sign in as, saved once and chosen by any number of hosts and
/// groups: a username with a key, a saved password, or neither (the
/// password is asked at each connection). Changing it changes every host
/// that uses it.
class IdentityEntry extends VaultEntry {
  const IdentityEntry({required super.id, required this.name, required this.username, this.password, this.keyId});

  static const recordType = 'identity';

  final String name;
  final String username;
  final String? password;

  /// A [KeyEntry] id; with one, the identity signs in with the key.
  final String? keyId;

  HostAuth get auth => keyId != null ? HostAuth.key : HostAuth.password;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'name': name, 'username': username, 'password': password, 'key_id': keyId};

  static IdentityEntry fromJson(String id, Map<String, dynamic> d) => IdentityEntry(
    id: id,
    name: d['name'] as String,
    username: d['username'] as String,
    password: d['password'] as String?,
    keyId: d['key_id'] as String?,
  );
}

class DatabaseEntry extends VaultEntry {
  const DatabaseEntry({
    required super.id,
    required this.hostId,
    required this.kind,
    this.container = '',
    this.project = '',
    this.service = '',
    this.number = '',
    required this.port,
    required this.username,
    required this.password,
    required this.database,
  });

  static const recordType = 'database';

  final String hostId;
  final DatabaseKind kind;
  final String container;
  final String project;
  final String service;
  final String number;
  final int port;
  final String username;
  final String? password;
  final String database;

  bool get asksForPassword => password == null;

  bool get isInContainer => container.isNotEmpty;

  bool isIn(ServerContainer other) =>
      isInContainer &&
      other.database == kind &&
      (project.isEmpty
          ? other.project.isEmpty && other.name == container
          : (other.project, other.service, other.number) == (project, service, number));

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'host_id': hostId,
    'kind': kind.name,
    'container': container,
    'project': project,
    'service': service,
    'number': number,
    'port': port,
    'username': username,
    'password': password,
    'database': database,
  };

  static DatabaseEntry fromJson(String id, Map<String, dynamic> d) => DatabaseEntry(
    id: id,
    hostId: d['host_id'] as String,
    kind: DatabaseKind.values.byName(d['kind'] as String),
    container: d['container'] as String? ?? '',
    project: d['project'] as String? ?? '',
    service: d['service'] as String? ?? '',
    number: d['number'] as String? ?? '',
    port: d['port'] as int,
    username: d['username'] as String,
    password: d['password'] as String?,
    database: d['database'] as String,
  );
}

/// A SOCKS5 or HTTP proxy that hosts may be reached through.
class ProxyEntry extends VaultEntry {
  const ProxyEntry({
    required super.id,
    required this.name,
    this.kind = ProxyKind.socks5,
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  static const recordType = 'proxy';

  final String name;
  final ProxyKind kind;
  final String host;
  final int port;
  final String? username;
  final String? password;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'name': name,
    'kind': kind.name,
    'host': host,
    'port': port,
    'username': username,
    'password': password,
  };

  static ProxyEntry fromJson(String id, Map<String, dynamic> d) => ProxyEntry(
    id: id,
    name: d['name'] as String,
    kind: ProxyKind.values.byName(d['kind'] as String? ?? 'socks5'),
    host: d['host'] as String,
    port: d['port'] as int,
    username: d['username'] as String?,
    password: d['password'] as String?,
  );

  ProxyConfig get config => ProxyConfig(kind: kind, host: host, port: port, username: username, password: password);
}

class RelayEntry extends VaultEntry {
  const RelayEntry({required super.id, required this.name, required this.agentId});

  static const recordType = 'relay';

  final String name;
  final String agentId;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'name': name, 'agent_id': agentId};

  static RelayEntry fromJson(String id, Map<String, dynamic> d) =>
      RelayEntry(id: id, name: d['name'] as String, agentId: d['agent_id'] as String);
}

/// Environment variables written one per line as NAME=value. Null when a
/// line is not one; blank lines are skipped.
Map<String, String>? parseEnv(String text) {
  final result = <String, String>{};
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) return null;
    final name = line.substring(0, eq).trim();
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) return null;
    result[name] = line.substring(eq + 1);
  }
  return result;
}

const unreadableEnv = {'': ''};

String formatEnv(Map<String, String> env) => [for (final e in env.entries) '${e.key}=${e.value}'].join('\n');

enum HostSort { name, lastUsed, added }

/// The user's preferences, one record with a fixed id on every device, so
/// they sync and a change on one device reaches the others.
class PreferencesEntry extends VaultEntry {
  const PreferencesEntry({
    this.terminalTheme,
    this.fontSize,
    this.terminalType,
    this.autocomplete,
    this.inputLine,
    this.detectSystem,
    this.serverUsage,
    this.serverHistory,
    this.autoLockMinutes,
    this.fontFamily,
    this.lineHeight,
    this.cursorStyle,
    this.bell,
    this.scrollback,
    this.copyOnSelect,
    this.autoReconnect,
    this.keepAliveSeconds,
    this.postQuantum,
    this.saveCommands,
    this.highlight,
    this.highlightErrors,
    this.highlightWarnings,
    this.highlightSuccess,
    this.hostSort,
    this.hostsAsList,
    this.connectOnDoubleClick,
    this.rightClickPaste,
    this.confirmMultilinePaste,
    this.programClipboard,
    this.gestureArrows,
    this.gestureDoubleTapTab,
    this.gestureTwoFingers,
    this.gestureThreeFingers,
    this.arrowSpeed,
    this.volumeUpKey,
    this.volumeDownKey,
    this.shakeKey,
    this.keyBar,
  }) : super(id: fixedId);

  static const recordType = 'preferences';
  static const fixedId = '00000000-0000-4000-8000-000000000001';

  /// A theme id from lib/terminal/terminal_themes.dart; null is the default.
  final String? terminalTheme;
  final double? fontSize;
  final String? terminalType;

  final bool? autocomplete;
  final bool? inputLine;
  final bool? detectSystem;
  final bool? serverUsage;
  final bool? serverHistory;

  bool get readsServerHistory => serverHistory ?? autocomplete ?? true;

  final int? autoLockMinutes;

  static const defaultAutoLockMinutes = 15;
  static const _longestLockOfOlderVersions = 60;
  static const _longerAutoLockChoices = [240, 480, 720];
  static const autoLockChoices = [1, 5, 15, 30, _longestLockOfOlderVersions, ..._longerAutoLockChoices];

  Duration get autoLock => Duration(minutes: autoLockMinutes ?? defaultAutoLockMinutes);

  // The terminal's look and behavior (lib/terminal/terminal_options.dart
  // reads them, with their defaults). Null is the default.
  final String? fontFamily;
  final double? lineHeight;

  /// block, underline, or bar.
  final String? cursorStyle;

  /// none, visual, or sound.
  final String? bell;

  /// Lines kept above the screen, for new sessions.
  final int? scrollback;
  final bool? copyOnSelect;
  final bool? autoReconnect;

  final int? keepAliveSeconds;
  static const defaultKeepAliveSeconds = 10;
  static const keepAliveChoices = [0, 10, 30, 60, 300];

  final bool? postQuantum;

  final bool? saveCommands;

  /// Keywords that stand out in the terminal; null lists are the defaults.
  final bool? highlight;
  final List<String>? highlightErrors;
  final List<String>? highlightWarnings;
  final List<String>? highlightSuccess;

  final HostSort? hostSort;

  final bool? hostsAsList;
  final bool? connectOnDoubleClick;
  final bool? rightClickPaste;
  final bool? confirmMultilinePaste;
  final bool? programClipboard;
  final bool? gestureArrows;
  final bool? gestureDoubleTapTab;
  final bool? gestureTwoFingers;
  final bool? gestureThreeFingers;
  final String? arrowSpeed;
  final String? volumeUpKey;
  final String? volumeDownKey;
  final String? shakeKey;
  final List<Object?>? keyBar;

  PreferencesEntry copyWith({
    String? terminalTheme,
    double? fontSize,
    String? terminalType,
    bool? autocomplete,
    bool? inputLine,
    bool? detectSystem,
    bool? serverUsage,
    bool? serverHistory,
    int? Function()? autoLockMinutes,
    String? fontFamily,
    double? lineHeight,
    String? cursorStyle,
    String? bell,
    int? scrollback,
    bool? copyOnSelect,
    bool? autoReconnect,
    int? keepAliveSeconds,
    bool? postQuantum,
    bool? saveCommands,
    bool? highlight,
    List<String>? highlightErrors,
    List<String>? highlightWarnings,
    List<String>? highlightSuccess,
    HostSort? hostSort,
    bool? hostsAsList,
    bool? connectOnDoubleClick,
    bool? rightClickPaste,
    bool? confirmMultilinePaste,
    bool? programClipboard,
    bool? gestureArrows,
    bool? gestureDoubleTapTab,
    bool? gestureTwoFingers,
    bool? gestureThreeFingers,
    String? arrowSpeed,
    String? volumeUpKey,
    String? volumeDownKey,
    String? shakeKey,
    List<Object?>? keyBar,
  }) => PreferencesEntry(
    terminalTheme: terminalTheme ?? this.terminalTheme,
    fontSize: fontSize ?? this.fontSize,
    terminalType: terminalType ?? this.terminalType,
    autocomplete: autocomplete ?? this.autocomplete,
    inputLine: inputLine ?? this.inputLine,
    detectSystem: detectSystem ?? this.detectSystem,
    serverUsage: serverUsage ?? this.serverUsage,
    serverHistory: serverHistory ?? this.serverHistory,
    autoLockMinutes: autoLockMinutes != null ? autoLockMinutes() : this.autoLockMinutes,
    fontFamily: fontFamily ?? this.fontFamily,
    lineHeight: lineHeight ?? this.lineHeight,
    cursorStyle: cursorStyle ?? this.cursorStyle,
    bell: bell ?? this.bell,
    scrollback: scrollback ?? this.scrollback,
    copyOnSelect: copyOnSelect ?? this.copyOnSelect,
    autoReconnect: autoReconnect ?? this.autoReconnect,
    keepAliveSeconds: keepAliveSeconds ?? this.keepAliveSeconds,
    postQuantum: postQuantum ?? this.postQuantum,
    saveCommands: saveCommands ?? this.saveCommands,
    highlight: highlight ?? this.highlight,
    highlightErrors: highlightErrors ?? this.highlightErrors,
    highlightWarnings: highlightWarnings ?? this.highlightWarnings,
    highlightSuccess: highlightSuccess ?? this.highlightSuccess,
    hostSort: hostSort ?? this.hostSort,
    hostsAsList: hostsAsList ?? this.hostsAsList,
    connectOnDoubleClick: connectOnDoubleClick ?? this.connectOnDoubleClick,
    rightClickPaste: rightClickPaste ?? this.rightClickPaste,
    confirmMultilinePaste: confirmMultilinePaste ?? this.confirmMultilinePaste,
    programClipboard: programClipboard ?? this.programClipboard,
    gestureArrows: gestureArrows ?? this.gestureArrows,
    gestureDoubleTapTab: gestureDoubleTapTab ?? this.gestureDoubleTapTab,
    gestureTwoFingers: gestureTwoFingers ?? this.gestureTwoFingers,
    gestureThreeFingers: gestureThreeFingers ?? this.gestureThreeFingers,
    arrowSpeed: arrowSpeed ?? this.arrowSpeed,
    volumeUpKey: volumeUpKey ?? this.volumeUpKey,
    volumeDownKey: volumeDownKey ?? this.volumeDownKey,
    shakeKey: shakeKey ?? this.shakeKey,
    keyBar: keyBar ?? this.keyBar,
  );

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'terminal_theme': terminalTheme,
    'font_size': fontSize,
    'terminal_type': terminalType,
    'autocomplete': autocomplete,
    'input_line': inputLine,
    'detect_system': detectSystem,
    'server_usage': serverUsage,
    'server_history': serverHistory,
    'auto_lock_minutes': _longerAutoLockChoices.contains(autoLockMinutes)
        ? _longestLockOfOlderVersions
        : autoLockMinutes,
    'auto_lock_longer_minutes': _longerAutoLockChoices.contains(autoLockMinutes) ? autoLockMinutes : null,
    'font_family': fontFamily,
    'line_height': lineHeight,
    'cursor_style': cursorStyle,
    'bell': bell,
    'scrollback': scrollback,
    'copy_on_select': copyOnSelect,
    'auto_reconnect': autoReconnect,
    'keep_alive_seconds': keepAliveSeconds,
    'post_quantum_kex': postQuantum,
    'save_commands': saveCommands,
    'highlight': highlight,
    'highlight_errors': highlightErrors,
    'highlight_warnings': highlightWarnings,
    'highlight_success': highlightSuccess,
    'host_sort': hostSort?.name,
    'hosts_as_list': hostsAsList,
    'connect_on_double_click': connectOnDoubleClick,
    'right_click_paste': rightClickPaste,
    'confirm_multiline_paste': confirmMultilinePaste,
    'program_clipboard': programClipboard,
    'gesture_arrows': gestureArrows,
    'gesture_double_tap_tab': gestureDoubleTapTab,
    'gesture_two_fingers': gestureTwoFingers,
    'gesture_three_fingers': gestureThreeFingers,
    'arrow_speed': arrowSpeed,
    'volume_up_key': volumeUpKey,
    'volume_down_key': volumeDownKey,
    'shake_key': shakeKey,
    'key_bar': keyBar,
  };

  static int? _autoLockIn(Map<String, dynamic> d) {
    final minutes = d['auto_lock_minutes'], longer = d['auto_lock_longer_minutes'];
    if (minutes == _longestLockOfOlderVersions && _longerAutoLockChoices.contains(longer)) return longer as int;
    return autoLockChoices.contains(minutes) && !_longerAutoLockChoices.contains(minutes) ? minutes as int : null;
  }

  static PreferencesEntry fromJson(String id, Map<String, dynamic> d) => PreferencesEntry(
    terminalTheme: d['terminal_theme'] as String?,
    fontSize: (d['font_size'] as num?)?.toDouble(),
    terminalType: d['terminal_type'] as String?,
    autocomplete: d['autocomplete'] as bool?,
    inputLine: d['input_line'] as bool?,
    detectSystem: d['detect_system'] as bool?,
    serverUsage: d['server_usage'] as bool?,
    serverHistory: d['server_history'] as bool?,
    autoLockMinutes: _autoLockIn(d),
    fontFamily: d['font_family'] as String?,
    lineHeight: (d['line_height'] as num?)?.toDouble(),
    cursorStyle: d['cursor_style'] as String?,
    bell: d['bell'] as String?,
    scrollback: d['scrollback'] as int?,
    copyOnSelect: d['copy_on_select'] as bool?,
    autoReconnect: d['auto_reconnect'] as bool?,
    keepAliveSeconds: keepAliveChoices.contains(d['keep_alive_seconds']) ? d['keep_alive_seconds'] as int : null,
    postQuantum: d['post_quantum_kex'] as bool?,
    saveCommands: d['save_commands'] as bool?,
    highlight: d['highlight'] as bool?,
    highlightErrors: (d['highlight_errors'] as List?)?.cast<String>().toList(),
    highlightWarnings: (d['highlight_warnings'] as List?)?.cast<String>().toList(),
    highlightSuccess: (d['highlight_success'] as List?)?.cast<String>().toList(),
    hostSort: HostSort.values.asNameMap()[d['host_sort']],
    hostsAsList: d['hosts_as_list'] as bool?,
    connectOnDoubleClick: d['connect_on_double_click'] as bool?,
    rightClickPaste: d['right_click_paste'] as bool?,
    confirmMultilinePaste: d['confirm_multiline_paste'] as bool?,
    programClipboard: d['program_clipboard'] as bool?,
    gestureArrows: d['gesture_arrows'] as bool?,
    gestureDoubleTapTab: d['gesture_double_tap_tab'] as bool?,
    gestureTwoFingers: d['gesture_two_fingers'] as bool?,
    gestureThreeFingers: d['gesture_three_fingers'] as bool?,
    arrowSpeed: d['arrow_speed'] as String?,
    volumeUpKey: d['volume_up_key'] as String?,
    volumeDownKey: d['volume_down_key'] as String?,
    shakeKey: d['shake_key'] as String?,
    keyBar: d['key_bar'] as List?,
  );
}

class FoldedGroupsEntry extends VaultEntry {
  const FoldedGroupsEntry(this.groups) : super(id: fixedId);

  static const recordType = 'folded_groups';
  static const fixedId = '00000000-0000-4000-8000-000000000002';

  final List<String> groups;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'groups': groups};

  static FoldedGroupsEntry fromJson(String id, Map<String, dynamic> d) =>
      FoldedGroupsEntry([...(d['groups'] as List).cast<String>()]);
}

class AppSettingEntry extends VaultEntry {
  const AppSettingEntry({required super.id, required this.values});

  static const recordType = 'app_setting';

  final Map<String, Object?> values;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'values': values};

  static AppSettingEntry fromJson(String id, Map<String, dynamic> d) =>
      AppSettingEntry(id: id, values: (d['values'] as Map).cast<String, Object?>());
}

/// One connection, for the history: where, when, from which device, and
/// how it ended. Encrypted and synced like every record.
class ConnectionLogEntry extends VaultEntry {
  const ConnectionLogEntry({
    required super.id,
    required this.label,
    required this.startedAt,
    this.hostId,
    this.endedAt,
    this.device,
    this.failed = false,
    this.protocol,
    this.files = false,
    this.agentId,
  });

  static const recordType = 'connection';

  /// The saved host, when the connection came from one.
  final String? hostId;

  /// user@host:port at the time.
  final String label;
  final DateTime startedAt;
  final DateTime? endedAt;

  /// The device name, when this device has a sync account.
  final String? device;

  /// The connection did not open, or it ended with an error.
  final bool failed;
  final ConnectionProtocol? protocol;
  final bool files;
  final String? agentId;

  ConnectionLogEntry ended(DateTime at, {required bool failed}) => ConnectionLogEntry(
    id: id,
    label: label,
    startedAt: startedAt,
    hostId: hostId,
    endedAt: at,
    device: device,
    failed: failed,
    protocol: protocol,
    files: files,
    agentId: agentId,
  );

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'host_id': hostId,
    'label': label,
    'started_at': startedAt.toUtc().toIso8601String(),
    'ended_at': endedAt?.toUtc().toIso8601String(),
    'device': device,
    'failed': failed,
    if (protocol != null) 'protocol': protocol!.name,
    if (files) 'files': true,
    'agent_id': ?agentId,
  };

  static ConnectionLogEntry fromJson(String id, Map<String, dynamic> d) => ConnectionLogEntry(
    id: id,
    hostId: d['host_id'] as String?,
    label: d['label'] as String,
    startedAt: DateTime.parse(d['started_at'] as String),
    endedAt: d['ended_at'] == null ? null : DateTime.parse(d['ended_at'] as String),
    device: d['device'] as String?,
    failed: d['failed'] as bool? ?? false,
    protocol: ConnectionProtocol.values.asNameMap()[d['protocol']],
    files: d['files'] == true,
    agentId: d['agent_id'] as String?,
  );
}

enum ForwardKind { local, remote, dynamic }

/// A port forwarding rule through a saved host. Local: listen here on the
/// bind address and connect from the server to the destination. Remote:
/// listen on the server and connect from here to the destination. Dynamic:
/// a SOCKS5 proxy here whose connections leave from the server.
class PortForwardEntry extends VaultEntry {
  const PortForwardEntry({
    required super.id,
    required this.name,
    required this.hostId,
    this.kind = ForwardKind.local,
    this.bindHost = '127.0.0.1',
    required this.bindPort,
    this.destHost = '',
    this.destPort = 0,
    this.autoStart = false,
  });

  static const recordType = 'port_forward';

  final String name;
  final String hostId;
  final ForwardKind kind;
  final String bindHost;
  final int bindPort;

  /// Unused for dynamic forwarding.
  final String destHost;
  final int destPort;

  final bool autoStart;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'name': name,
    'host_id': hostId,
    'kind': kind.name,
    'bind_host': bindHost,
    'bind_port': bindPort,
    'dest_host': destHost,
    'dest_port': destPort,
    'auto_start': autoStart,
  };

  static PortForwardEntry fromJson(String id, Map<String, dynamic> d) => PortForwardEntry(
    id: id,
    name: d['name'] as String,
    hostId: d['host_id'] as String,
    kind: ForwardKind.values.byName(d['kind'] as String? ?? 'local'),
    bindHost: d['bind_host'] as String? ?? '127.0.0.1',
    bindPort: d['bind_port'] as int,
    destHost: d['dest_host'] as String? ?? '',
    destPort: d['dest_port'] as int? ?? 0,
    autoStart: d['auto_start'] as bool? ?? false,
  );

  /// How the rule reads, as in ssh: -L 8080:db:5432, -R, or -D.
  String get summary => switch (kind) {
    ForwardKind.local => '$bindPort \u2192 $destHost:$destPort',
    ForwardKind.remote => 'server:$bindPort \u2192 $destHost:$destPort',
    ForwardKind.dynamic => 'SOCKS5 $bindHost:$bindPort',
  };
}
