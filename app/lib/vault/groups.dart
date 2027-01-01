import 'entry_merge.dart';
import 'host_folders.dart';
import 'models.dart';
import 'take_back.dart';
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

Future<TakeBack> moveGroup(Vault vault, String from, String to) => changeForNow(
  vault,
  entries: [
    ..._rebased(vault, from, (inside) => canonicalGroup('$to/$inside')),
    ..._refolded(vault, from, (group) => canonicalGroup('$to/${group.substring(from.length)}')),
  ],
);

List<String> foldedGroups(Vault vault) => switch (vault) {
  SharedVault(:final foldedGroups) => foldedGroups,
  _ => vault.entry<FoldedGroupsEntry>(FoldedGroupsEntry.fixedId)?.groups ?? const [],
};

Future<void> foldGroup(Vault vault, String path, {required bool folded}) async {
  final known = {...groupPaths(vault), ''};
  final others = foldedGroups(vault).where((group) => group != path && known.contains(group));
  final now = [...others, if (folded) path];
  if (vault is SharedVault) {
    vault.foldedGroups = now;
  } else {
    await vault.put(FoldedGroupsEntry(now));
  }
}

List<FoldedGroupsEntry> _refolded(Vault vault, String from, String? Function(String group) place) {
  final folded = foldedGroups(vault);
  if (vault is SharedVault || !folded.any((group) => isInGroup(from, group))) return const [];
  return [
    FoldedGroupsEntry([for (final group in folded) ?(isInGroup(from, group) ? place(group) : group)]),
  ];
}

Future<TakeBack> deleteGroupKeepingHosts(Vault vault, String path) {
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
      if (!isInGroup(path, h.group)) h,
    for (final g in vault.groups)
      if (!isInGroup(path, g.name)) g,
  ];
  final taken = groupPathsOf(outside);
  final givingSettings = {
    for (final e in outside.whereType<GroupEntry>())
      if (!e.isOnlyAName) canonicalGroup(e.name),
  }.difference({...ancestorsOf(parent), parent});
  final names = numberedNames({
    for (final e in raised)
      if (e is GroupEntry && taken.contains(e.name) && (!e.isOnlyAName || cloudLinksOf(vault, [e]).isNotEmpty)) e.name,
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
  final refolded = _refolded(
    vault,
    path,
    (group) => group == path ? null : canonicalGroup('$parent/${group.substring(path.length)}'),
  );
  return changeForNow(vault, entries: [...moved, ...refolded], deleting: [...own, ...merged, ..._cloudsOf(vault, own)]);
}

Future<TakeBack> deleteGroupWithHosts(Vault vault, String path) {
  final groups = [
    for (final g in vault.groups)
      if (isInGroup(path, g.name)) g,
  ];
  return changeForNow(vault, deleting: [...hostsInGroup(vault, path), ...groups, ..._cloudsOf(vault, groups)]);
}

List<HostEntry> hostsInGroup(Vault vault, String path) => [
  for (final h in vault.hosts)
    if (isInGroup(path, h.group)) h,
];

List<CloudLinkEntry> cloudLinksOf(Vault vault, List<GroupEntry> groups) => [
  for (final link in vault.cloudLinks)
    if (groups.any((g) => g.id == link.groupId)) link,
];

List<VaultEntry> _cloudsOf(Vault vault, List<GroupEntry> groups) => [
  for (final link in cloudLinksOf(vault, groups)) ...linkWithItsRefresh(vault, link),
];

List<VaultEntry> linkWithItsRefresh(Vault vault, CloudLinkEntry link) => [link, ?vault.lastCloudRefresh(link.id)];

bool isInGroup(String path, String group) {
  final canonical = canonicalGroup(group);
  return canonical == path || canonical.startsWith('$path/');
}

List<VaultEntry> _rebased(Vault vault, String from, String Function(String inside) place) {
  String moved(String group) => place(canonicalGroup(group).substring(from.length));
  return [
    for (final h in vault.hosts)
      if (isInGroup(from, h.group)) h.copyWith(group: moved(h.group)),
    for (final g in vault.groups)
      if (isInGroup(from, g.name)) g.renamed(moved(g.name)),
  ];
}
