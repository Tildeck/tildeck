import 'entry_merge.dart';
import 'groups.dart';
import 'host_folders.dart';
import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

class FolderPlace {
  FolderPlace.asNew(this.path, Vault target) : merges = false, _existing = const {}, to = _freeName(path, target);

  FolderPlace.into(this.path, Vault target)
    : merges = true,
      _existing = groupPaths(target),
      to = _asSpelledIn(groupPaths(target), leafOf(path));

  FolderPlace onLatest(Vault target) =>
      merges && isTaken(path, target) ? FolderPlace.into(path, target) : FolderPlace.asNew(path, target);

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

  List<GroupEntry> groupsOf(Vault from) {
    final inside = [
      for (final group in from.groups)
        if (isInGroup(path, group.name)) group,
    ];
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
    return (merges ? flattened() : host).changedBy({
          'group': placeOf(host.group),
          'cloud': null,
          if (!merges && host.auth != HostAuth.key) 'key_id': null,
        })
        as HostEntry;
  }
}
