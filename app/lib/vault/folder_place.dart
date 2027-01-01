import '../mosh/start.dart' show defaultMoshCommand;
import '../ssh/ssh_connector.dart' show TerminalCharset;
import 'entry_merge.dart';
import 'groups.dart';
import 'host_folders.dart';
import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

class FolderPlace {
  FolderPlace.asNew(this.path, this.target) : merges = false, _existing = const {}, to = _freeName(path, target);

  FolderPlace.into(this.path, this.target)
    : merges = true,
      _existing = groupPaths(target),
      to = _asSpelledIn(groupPaths(target), leafOf(path));

  FolderPlace onLatest(Vault target) =>
      merges && isTaken(path, target) ? FolderPlace.into(path, target) : FolderPlace.asNew(path, target);

  final Vault target;
  final String path;
  final String to;
  final bool merges;
  final Set<String> _existing;

  static const _topWithoutEntry = 'moved-folder';

  static bool isTaken(String path, Vault target) => groupNameTaken(target, leafOf(path));

  static String _freeName(String path, Vault target) {
    final name = leafOf(path);
    return isTaken(path, target) ? numberedNames({name}, taken: groupPaths(target))[name]! : name;
  }

  static String _asSpelledIn(Set<String> existing, String path) =>
      existing.where((other) => other.toLowerCase() == path.toLowerCase()).firstOrNull ?? path;

  String placeOf(String group) => [
    for (final name in canonicalGroup(group).substring(path.length).split('/'))
      if (name.isNotEmpty) name,
  ].fold(to, (parent, name) => _asSpelledIn(_existing, childPath(parent, name)));

  List<GroupEntry> inside(Vault from) => [
    for (final group in from.groups)
      if (isInGroup(path, group.name)) group,
  ];

  List<GroupEntry> groupsOf(Vault from) {
    final inside = this.inside(from);
    if (merges) return [for (final group in inside) GroupEntry(id: group.id, name: placeOf(group.name))];
    final own = from.groupNamed(path);
    final top =
        (own ?? GroupEntry(id: _topWithoutEntry, name: path)).changedBy({
              ...settingsStandingAlone(from, path),
              'name': to,
            })
            as GroupEntry;
    return [
      if (own != null || !top.isOnlyAName) top,
      for (final group in inside)
        if (group.id != own?.id) group.renamed(placeOf(group.name)),
    ];
  }

  HostEntry? placed(HostEntry host, {required HostEntry Function() flattened}) {
    if (!isInGroup(path, host.group)) return null;
    final place = placeOf(host.group);
    final moved = merges ? flattened() : host;
    return moved.changedBy({
          'group': place,
          'cloud': null,
          if (merges) ..._withoutSettingsOf(GroupSettings.of(target, place), moved),
          if (!merges && host.auth != HostAuth.key) 'key_id': null,
        })
        as HostEntry;
  }

  static Map<String, Object?> _withoutSettingsOf(GroupSettings group, HostEntry host) => {
    if (host.charset == null && group.charset != null) 'own_charset': TerminalCharset.utf8.name,
    if (host.backspaceIsCtrlH == null && group.backspaceIsCtrlH != null) 'own_backspace_is_ctrl_h': false,
    if (host.isSsh && host.ownSignIn == null && group.ownSignIn != null) 'own_sign_in': false,
    if (!host.isSerial) ...{
      if ((host.isTelnet ? group.telnetPort : group.port) != null) 'own_port': true,
      if (host.telnet case final telnet? when group.telnetPort != null)
        'telnet': {...telnet.toJson(), 'own_port': true},
      if (host.jumpHostId == null && group.jumpHostIds != null) 'no_jump_host': true,
      if (host.proxyId == null && group.proxyId != null) 'no_proxy': true,
      if (host.startupSnippetId == null && group.startupSnippetId != null) 'no_startup_snippet': true,
      if (host.agentForwarding == null && group.agentForwarding != null) 'own_agent_forwarding': false,
      if (host.allowOldAlgorithms == null && group.allowOldAlgorithms != null) 'own_allow_old_algorithms': false,
      if (host.mosh == null && group.mosh != null) 'own_mosh': false,
      if (host.mosh == true && host.moshCommand == null && group.moshCommand != null)
        'mosh_command': defaultMoshCommand,
    },
  };
}
