import 'dart:convert';

import '../cloud/host_ids.dart';
import 'host_folders.dart';
import 'models.dart';

class EntryMerge {
  const EntryMerge(this.add, this.already, this.movedIds);

  final List<VaultEntry> add;
  final int already;
  final Map<String, String> movedIds;
}

EntryMerge mergeEntries({
  required Iterable<VaultEntry> mine,
  required Iterable<VaultEntry> theirs,
  required Set<String> taken,
  required String Function() newId,
}) => _Joining(mine, theirs, taken, newId).merge();

class _Joining {
  _Joining(this.mine, this.theirs, this.taken, this.newId);

  final Iterable<VaultEntry> mine;
  final Iterable<VaultEntry> theirs;
  final Set<String> taken;
  final String Function() newId;

  late final _mineById = {for (final e in mine) e.id: e};
  late final _mySettings = _settingsByGroup(mine);
  late final _myHostGroups = groupPathsOf(mine.whereType<HostEntry>());

  late final _theirLinks = {for (final link in theirs.whereType<CloudLinkEntry>()) link.id: link};
  late final _theirSettings = _settingsByGroup(theirs);
  late final _theirGroups = groupPathsOf(theirs);
  late final _theirContent = {for (final e in theirs) e.id: contentOf(e)};
  late final _theirIdByContent = {for (final MapEntry(key: id, value: content) in _theirContent.entries) content: id};
  late final _theirIdByPlace = {
    for (final e in theirs) ?_place(e is GroupEntry ? GroupEntry(id: e.id, name: e.name) : e): e.id,
  };

  final _broughtAs = <String, String>{};
  var _ids = <String, String>{};

  EntryMerge merge() {
    int brought;
    do {
      brought = _broughtAs.length;
      _ids = {};
      mine.forEach(_settle);
    } while (_broughtAs.length != brought);

    final add = _knownToTheirLinks(mine.where((e) => _broughtAs.containsKey(e.id)).toList());
    final names = numberedNames(
      groupPathsOf(add).where(_standsBesideTheirs).toSet(),
      taken: groupPathsOf(mine.followedBy(theirs)),
    );
    return EntryMerge(
      [for (final e in add) referringTo(regrouped(e, names), _ids)],
      mine.length - add.length,
      {
        for (final MapEntry(key: before, value: now) in _ids.entries)
          if (now != before) before: now,
      },
    );
  }

  List<VaultEntry> _knownToTheirLinks(List<VaultEntry> add) {
    CloudLinkEntry? newLinkOf(VaultEntry entry) => switch (entry) {
      HostEntry(:final cloud?) => switch (_theirLinks[_ids[cloud.linkId]]) {
        final link? when !link.seeds.contains(cloud.idSeed) => link,
        _ => null,
      },
      _ => null,
    };
    final used = {
      ...taken,
      for (final e in add)
        if (newLinkOf(e) == null) _ids[e.id]!,
    };
    return [
      for (final e in add)
        if (newLinkOf(e) case final link?) _madeBy(link, e as HostEntry, used) else e,
    ];
  }

  VaultEntry _madeBy(CloudLinkEntry link, HostEntry host, Set<String> used) {
    final cloud = host.cloud!, id = hostIdFor(link.hostIdSeed, cloud.machine);
    _ids[host.id] = used.add(id) ? id : newId();
    return host.changedBy({
      'cloud': {...cloud.toJson(), 'id_seed': link.hostIdSeed},
    });
  }

  void _settle(VaultEntry entry) {
    final id = entry.id;
    if (_ids.containsKey(id)) return;
    _ids[id] = _broughtAs[id] ?? id;
    if (_broughtAs.containsKey(id)) return;
    _ids[id] = _sameThere(entry) ?? (_broughtAs[id] = taken.contains(id) ? newId() : id);
  }

  String? _sameThere(VaultEntry entry) {
    if (_groupsAbove(entry).any(_standsBesideTheirs)) return null;
    if (entry is GroupEntry && entry.isOnlyAName && _standsBesideTheirs(canonicalGroup(entry.name))) return null;
    if (_theirIdByPlace[_place(entry)] case final id?) return id;
    final content = contentOf(entry, _settledId);
    return _theirContent[entry.id] == content ? entry.id : _theirIdByContent[content];
  }

  String _settledId(String id) {
    final entry = _mineById[id];
    if (entry == null) return id;
    _settle(entry);
    return _ids[id]!;
  }

  bool _standsBesideTheirs(String group) {
    final settings = _mySettings[group];
    if (settings == null) return _theirSettings.containsKey(group) && _myHostGroups.contains(group);
    settings.forEach(_settle);
    return _theirGroups.contains(group) && settings.any((e) => _broughtAs.containsKey(e.id));
  }
}

Map<String, List<GroupEntry>> _settingsByGroup(Iterable<VaultEntry> entries) {
  final groups = <String, List<GroupEntry>>{};
  for (final e in entries.whereType<GroupEntry>()) {
    if (!e.isOnlyAName) groups.putIfAbsent(canonicalGroup(e.name), () => []).add(e);
  }
  return groups;
}

Iterable<String> _withAncestors(String path) => path.isEmpty ? const [] : [...ancestorsOf(path), path];

Iterable<String> _groupsAbove(VaultEntry entry) => switch (entry) {
  HostEntry(:final group) => _withAncestors(canonicalGroup(group)),
  GroupEntry(:final name) => ancestorsOf(canonicalGroup(name)),
  _ => const [],
};

Set<String> groupPathsOf(Iterable<VaultEntry> entries) => {
  for (final e in entries)
    if (e is GroupEntry) ..._withAncestors(canonicalGroup(e.name)) else ..._groupsAbove(e),
};

Map<String, String> numberedNames(Set<String> clashing, {required Set<String> taken}) {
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

VaultEntry regrouped(VaultEntry entry, Map<String, String> names) {
  String moved(String group) {
    final path = canonicalGroup(group);
    final outermost = _withAncestors(path).where(names.containsKey).firstOrNull;
    return outermost == null ? group : '${names[outermost]}${path.substring(outermost.length)}';
  }

  return switch (entry) {
    HostEntry(:final group) when moved(group) != group => entry.changedBy({'group': moved(group)}),
    GroupEntry(:final name) when moved(name) != name => entry.changedBy({'name': moved(name)}),
    _ => entry,
  };
}

String? _place(VaultEntry entry) => switch (entry) {
  PreferencesEntry() || FoldedGroupsEntry() => entry.type,
  AppSettingEntry(:final id) => id,
  KnownHostEntry(:final host, :final port) => '${KnownHostEntry.recordType} ${host.toLowerCase()}:$port',
  GroupEntry(:final name, isOnlyAName: true) => '${GroupEntry.recordType} ${canonicalGroup(name)}',
  _ => null,
};

String contentOf(VaultEntry entry, [String Function(String id)? idThere]) {
  final data = {...entry.newerFields, ...entry.dataJson()};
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
  return jsonEncode([entry.type, idThere == null ? data : _withIds(data, idThere)]);
}

Map<String, dynamic> _withIds(Map<String, Object?> data, String Function(String id) idThere) =>
    jsonDecode(jsonEncode(data), reviver: (_, value) => value is String ? idThere(value) : value)
        as Map<String, dynamic>;

VaultEntry referringTo(VaultEntry entry, Map<String, String> ids) => VaultEntry.fromJson(
  ids[entry.id] ?? entry.id,
  entry.type,
  _withIds({...entry.newerFields, ...entry.dataJson()}, (id) => ids[id] ?? id),
  schema: entry is UnknownEntry ? entry.schema : VaultEntry.currentSchema,
);
