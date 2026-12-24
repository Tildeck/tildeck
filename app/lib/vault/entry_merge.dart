import 'dart:convert';

import 'host_folders.dart';
import 'models.dart';

class EntryMerge {
  const EntryMerge(this.add, this.already);

  final List<VaultEntry> add;
  final int already;
}

EntryMerge mergeEntries({
  required Iterable<VaultEntry> mine,
  required Iterable<VaultEntry> theirs,
  required Set<String> taken,
  required String Function() newId,
}) {
  final byPlace = {for (final e in theirs) ?_place(e is GroupEntry ? GroupEntry(id: e.id, name: e.name) : e): e.id};
  final byContent = {for (final e in theirs) _content(e): e.id};
  final ids = <String, String>{};
  final open = mine.toList();
  final total = open.length;

  final theirGroups = {
    for (final e in theirs)
      if (e is GroupEntry) canonicalGroup(e.name),
  };
  Set<String> clashingGroups() => {
    for (final e in open)
      if (e is GroupEntry && e.hasSettings && theirGroups.contains(canonicalGroup(e.name))) canonicalGroup(e.name),
  };

  int before;
  do {
    before = open.length;
    final clashing = clashingGroups();
    open.removeWhere((e) {
      if (_groupsAbove(e).any(clashing.contains)) return false;
      final same = byPlace[_place(e)] ?? byContent[_content(_referringTo(e, ids))];
      if (same == null) return false;
      ids[e.id] = same;
      return true;
    });
  } while (open.length != before);

  final names = _freeNames(clashingGroups(), taken: _groupPaths(mine.followedBy(theirs)));
  for (final e in open) {
    if (taken.contains(e.id)) ids[e.id] = newId();
  }
  return EntryMerge([for (final e in open) _referringTo(_regrouped(e, names), ids)], total - open.length);
}

Iterable<String> _withAncestors(String path) => path.isEmpty ? const [] : [...ancestorsOf(path), path];

Iterable<String> _groupsAbove(VaultEntry entry) => switch (entry) {
  HostEntry(:final group) => _withAncestors(canonicalGroup(group)),
  GroupEntry(:final name) => ancestorsOf(canonicalGroup(name)),
  _ => const [],
};

Set<String> _groupPaths(Iterable<VaultEntry> entries) => {
  for (final e in entries)
    if (e is GroupEntry) ..._withAncestors(canonicalGroup(e.name)) else ..._groupsAbove(e),
};

Map<String, String> _freeNames(Set<String> clashing, {required Set<String> taken}) {
  final used = {for (final path in taken) path.toLowerCase()};
  final names = <String, String>{};
  for (final path in clashing) {
    var number = 2;
    while (!used.add('$path ($number)'.toLowerCase())) {
      number++;
    }
    names[path] = '$path ($number)';
  }
  return names;
}

VaultEntry _regrouped(VaultEntry entry, Map<String, String> names) {
  String moved(String group) {
    final path = canonicalGroup(group);
    final outermost = _withAncestors(path).where(names.containsKey).firstOrNull;
    return outermost == null ? group : '${names[outermost]}${path.substring(outermost.length)}';
  }

  return switch (entry) {
    HostEntry(:final group) when moved(group) != group => entry.copyWith(group: moved(group)),
    GroupEntry(:final name) when moved(name) != name => entry.renamed(moved(name)),
    _ => entry,
  };
}

String? _place(VaultEntry entry) => switch (entry) {
  PreferencesEntry() => PreferencesEntry.recordType,
  KnownHostEntry(:final host, :final port) => '${KnownHostEntry.recordType} ${host.toLowerCase()}:$port',
  GroupEntry(:final name, hasSettings: false) => '${GroupEntry.recordType} ${canonicalGroup(name)}',
  _ => null,
};

String _content(VaultEntry entry) {
  final data = {...entry.dataJson()};
  switch (entry) {
    case HostEntry():
      data.remove('created_at');
      data['cloud'] = entry.cloud?.toJson()?..remove('id_seed');
    case GroupEntry():
      data['name'] = canonicalGroup(entry.name);
    case SnippetEntry():
      data.remove('targets');
    case CloudLinkEntry():
      data
        ..remove('host_id_seed')
        ..remove('former_seeds');
    case CloudRefreshEntry():
      data
        ..remove('at')
        ..remove('result');
    default:
  }
  return jsonEncode([entry.type, data]);
}

VaultEntry _referringTo(VaultEntry entry, Map<String, String> ids) {
  if (ids.isEmpty) return entry;
  final data = jsonDecode(
    jsonEncode(entry.dataJson()),
    reviver: (_, value) => value is String ? ids[value] ?? value : value,
  );
  return VaultEntry.fromJson(
    ids[entry.id] ?? entry.id,
    entry.type,
    data as Map<String, dynamic>,
    schema: entry is UnknownEntry ? entry.schema : VaultEntry.currentSchema,
  );
}
