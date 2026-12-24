import 'host_folders.dart';
import 'models.dart';
import 'vault.dart';

Set<String> groupPaths(Vault vault) => {
  for (final path in [
    for (final h in vault.hosts) canonicalGroup(h.group),
    for (final g in vault.groups) canonicalGroup(g.name),
  ])
    if (path.isNotEmpty) ...[...ancestorsOf(path), path],
};

String parentOf(String path) => path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';

String childPath(String parent, String name) => canonicalGroup('$parent/$name');

bool groupNameTaken(Vault vault, String path, {String? renaming}) {
  final wanted = path.toLowerCase();
  return groupPaths(vault).any((p) => p != renaming && p.toLowerCase() == wanted);
}

Future<void> createGroup(Vault vault, String path) => vault.put(GroupEntry(id: vault.newId(), name: path));

Future<void> moveGroup(Vault vault, String from, String to) =>
    vault.putAll(_rebased(vault, from, (inside) => canonicalGroup('$to/$inside')));

class GroupRemoval {
  const GroupRemoval({required this.changed, required this.deleted});

  final List<VaultEntry> changed;
  final List<VaultEntry> deleted;

  Future<void> undo(Vault vault) => vault.putAll([...changed, ...deleted]);
}

Future<GroupRemoval> deleteGroupKeepingHosts(Vault vault, String path) async {
  final own = vault.groupNamed(path);
  final parent = parentOf(path);
  final taken = {for (final g in vault.groups) canonicalGroup(g.name)};
  final moved = _rebased(
    vault,
    path,
    (inside) => canonicalGroup('$parent/$inside'),
  ).where((e) => e.id != own?.id).where((e) => e is! GroupEntry || !taken.contains(e.name)).toList();
  final merged = [
    for (final g in vault.groups)
      if (_inside(path, g.name) && g.id != own?.id && moved.every((e) => e.id != g.id)) g,
  ];
  final removal = GroupRemoval(
    changed: [for (final e in moved) vault.entry<VaultEntry>(e.id)!],
    deleted: [
      ?own,
      ...merged,
      ..._cloudLinksOf(vault, [?own, ...merged]),
    ],
  );
  await vault.putAll(moved, deleting: [for (final e in removal.deleted) e.id]);
  return removal;
}

Future<GroupRemoval> deleteGroupWithHosts(Vault vault, String path) async {
  final groups = [
    for (final g in vault.groups)
      if (_inside(path, g.name)) g,
  ];
  final removal = GroupRemoval(
    changed: const [],
    deleted: [...hostsInGroup(vault, path), ...groups, ..._cloudLinksOf(vault, groups)],
  );
  await vault.putAll(const [], deleting: [for (final e in removal.deleted) e.id]);
  return removal;
}

List<HostEntry> hostsInGroup(Vault vault, String path) => [
  for (final h in vault.hosts)
    if (_inside(path, h.group)) h,
];

List<VaultEntry> _cloudLinksOf(Vault vault, List<GroupEntry> groups) => [
  for (final link in vault.cloudLinks)
    if (groups.any((g) => g.id == link.groupId)) ...linkWithItsRefresh(vault, link),
];

List<VaultEntry> linkWithItsRefresh(Vault vault, CloudLinkEntry link) => [link, ?vault.lastCloudRefresh(link.id)];

bool _inside(String path, String group) {
  final canonical = canonicalGroup(group);
  return canonical == path || canonical.startsWith('$path/');
}

List<VaultEntry> _rebased(Vault vault, String from, String Function(String inside) place) {
  String moved(String group) => place(canonicalGroup(group).substring(from.length));
  return [
    for (final h in vault.hosts)
      if (_inside(from, h.group)) h.copyWith(group: moved(h.group)),
    for (final g in vault.groups)
      if (_inside(from, g.name)) g.renamed(moved(g.name)),
  ];
}
