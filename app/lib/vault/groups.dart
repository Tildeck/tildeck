import 'entry_merge.dart';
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
  final own = [
    for (final g in vault.groups)
      if (canonicalGroup(g.name) == path) g,
  ];
  final parent = parentOf(path);
  final raised = _rebased(
    vault,
    path,
    (inside) => canonicalGroup('$parent/$inside'),
  ).where((e) => own.every((g) => g.id != e.id)).toList();
  final outside = [
    for (final h in vault.hosts)
      if (!_inside(path, h.group)) h,
    for (final g in vault.groups)
      if (!_inside(path, g.name)) g,
  ];
  final taken = groupPathsOf(outside);
  final givingSettings = {
    for (final e in outside.whereType<GroupEntry>())
      if (!e.isOnlyAName) canonicalGroup(e.name),
  }.difference({...ancestorsOf(parent), parent});
  final names = numberedNames({
    for (final e in raised)
      if (e is GroupEntry && taken.contains(e.name) && (!e.isOnlyAName || _cloudLinksOf(vault, [e]).isNotEmpty)) e.name,
    ...groupPathsOf(raised.whereType<HostEntry>()).intersection(givingSettings),
  }, taken: taken.union(groupPathsOf(raised)));
  final kept = {for (final e in outside.whereType<GroupEntry>()) canonicalGroup(e.name)};
  final moved = [
    for (final e in raised.map((e) => regrouped(e, names)))
      if (e is! GroupEntry || !kept.contains(e.name)) e,
  ];
  final merged = [
    for (final g in raised.whereType<GroupEntry>())
      if (moved.every((e) => e.id != g.id)) vault.entry<GroupEntry>(g.id)!,
  ];
  final removal = GroupRemoval(
    changed: [for (final e in moved) vault.entry<VaultEntry>(e.id)!],
    deleted: [...own, ...merged, ..._cloudLinksOf(vault, own)],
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
