import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import 'copy_between_vaults.dart' show referencesOf;
import 'entry_merge.dart';
import 'host_folders.dart';
import 'models.dart';
import 'vault.dart';

typedef PlaceHere = ({VaultEntry? entry, bool isTaken});

class RestoreItem {
  const RestoreItem(this.entries, this.here);

  final List<VaultEntry> entries;
  final List<PlaceHere> here;

  VaultEntry get entry => entries.first;
  String get id => entry.id;
  bool get isSettings => _isSetting(entry);
  bool get isDeleted => !isSettings && !here.single.isTaken;

  bool changesSameAs(RestoreItem other) => listEquals(here, other.here);
}

bool _isSetting(VaultEntry entry) => entry is PreferencesEntry || entry is AppSettingEntry;

class Restoration {
  Restoration(this.vault, Iterable<VaultEntry> backup) : _backup = {for (final entry in backup) entry.id: entry} {
    _matchPlaces();
    _matchContents();
    final settings = <VaultEntry>[];
    for (final entry in _backup.values.where(_isOffered)) {
      final here = _entryHere(entry);
      if (here is UnknownEntry || here != null && _isSame(here, entry)) continue;
      if (_isSetting(entry)) {
        settings.add(entry);
      } else {
        items.add(RestoreItem([entry], [_placeHere(entry)]));
      }
    }
    if (settings.isNotEmpty) {
      items.add(RestoreItem(settings, settings.map(_placeHere).toList()));
    }
  }

  final Vault vault;
  final Map<String, VaultEntry> _backup;
  final _idHere = <String, String>{};
  final items = <RestoreItem>[];

  void _matchPlaces() {
    final ids = <String, String>{};
    for (final entry in vault.everything) {
      if (_place(entry) case final place?) ids.putIfAbsent(place, () => entry.id);
    }
    for (final entry in _backup.values) {
      final place = _place(entry), sameId = vault.entry<VaultEntry>(entry.id);
      if (place == null || sameId != null && _place(sameId) == place) continue;
      _idHere[entry.id] = ids.putIfAbsent(place, () => sameId == null ? entry.id : vault.newId());
    }
  }

  void _matchContents() {
    final ids = <String, String>{};
    for (final entry in vault.everything) {
      if (!_backup.containsKey(entry.id)) ids.putIfAbsent(_contentOf(entry), () => entry.id);
    }
    final missing = [
      for (final entry in _backup.values)
        if (_place(entry) == null && !_isSetting(entry) && !_isHere(entry.id) && _isOffered(entry)) entry,
    ];
    int before;
    do {
      before = missing.length;
      missing.removeWhere((entry) {
        final id = ids[_contentOf(entry, _idOf)];
        if (id != null) _idHere[entry.id] = id;
        return id != null;
      });
    } while (missing.length != before);
  }

  Set<String> withNeeded(Iterable<RestoreItem> chosen) {
    final ids = <String>{};
    void take(VaultEntry entry) {
      if (!ids.add(entry.id)) return;
      _neededBy(entry).where((needed) => _isOffered(needed) && !_isHere(needed.id)).forEach(take);
    }

    for (final item in chosen) {
      item.entries.forEach(take);
    }
    return ids;
  }

  Future<int> restore(Iterable<RestoreItem> chosen) async {
    final ids = withNeeded(chosen);
    await vault.putAllOrNone([for (final id in ids) referringTo(_withKnownCloud(_backup[id]!, ids), _idHere)]);
    return items.where((item) => ids.contains(item.id)).length;
  }

  String _idOf(String id) => _idHere[id] ?? id;

  PlaceHere _placeHere(VaultEntry entry) => (entry: _entryHere(entry), isTaken: _isHere(entry.id));

  VaultEntry? _entryHere(VaultEntry entry) => vault.entry<VaultEntry>(_idOf(entry.id));

  bool _isHere(String id) => vault.entry<VaultEntry>(_idOf(id)) != null || vault.damaged.contains(_idOf(id));

  bool _canRefer<T extends VaultEntry>(String id) =>
      vault.entry<T>(_idOf(id)) != null || _backup[id] is T && !_isHere(id);

  bool _isSame(VaultEntry here, VaultEntry entry) {
    final told = here is HostEntry && entry is HostEntry ? entry.changedBy({'os': here.os?.name}) : entry;
    final content = _contentOf(here);
    return content == _contentOf(told) || content == _contentOf(told, _idOf);
  }

  bool _isOffered(VaultEntry entry) => switch (entry) {
    UnknownEntry() ||
    EntryOfOneAccount() ||
    SharedVaultNameEntry() ||
    SessionLogEntry() ||
    ConnectionLogEntry() ||
    CommandHistoryEntry() ||
    FoldedGroupsEntry() ||
    RelayEntry() ||
    CloudRefreshEntry() => false,
    KeyEntry(:final deviceKey) => deviceKey == null,
    DatabaseEntry(:final hostId) || PortForwardEntry(:final hostId) => _canRefer<HostEntry>(hostId),
    CloudLinkEntry(:final groupId) => _canRefer<GroupEntry>(groupId),
    _ => true,
  };

  Iterable<VaultEntry> _neededBy(VaultEntry entry) => [
    for (final id in referencesOf(entry)) ?_backup[id],
    ...switch (entry) {
      HostEntry(:final group) => _groupsOf(group),
      GroupEntry(:final name) => _groupsOf(name),
      SnippetEntry(:final folder, :final targets) => [
        ..._backup.values.whereType<SnippetFolderEntry>().where((f) => f.name == folder),
        for (final id in targets) ?_backup[id],
      ],
      WorkspaceEntry(:final hostIds) => [for (final id in hostIds) ?_backup[id]],
      CloudLinkEntry(:final groupId) => [?_backup[groupId]],
      _ => const [],
    },
  ];

  Iterable<GroupEntry> _groupsOf(String path) {
    final group = canonicalGroup(path), above = {group, ...ancestorsOf(group)};
    return _backup.values.whereType<GroupEntry>().where((entry) => above.contains(canonicalGroup(entry.name)));
  }

  VaultEntry _withKnownCloud(VaultEntry entry, Set<String> restored) => switch (entry) {
    HostEntry(:final cloud?) when !_isHere(cloud.linkId) && !restored.contains(cloud.linkId) => entry.changedBy({
      'cloud': null,
    }),
    _ => entry,
  };
}

String? _place(VaultEntry entry) => switch (entry) {
  GroupEntry(:final name) => '${GroupEntry.recordType} ${canonicalGroup(name)}',
  SnippetFolderEntry(:final name) => '${SnippetFolderEntry.recordType} $name',
  KnownHostEntry(:final host, :final port) => '${KnownHostEntry.recordType} ${host.toLowerCase()}:$port',
  _ => null,
};

String _contentOf(VaultEntry entry, [String Function(String id)? idHere]) => jsonEncode([
  contentOf(entry, idHere),
  if (entry is SnippetEntry) idHere == null ? entry.targets : entry.targets.map(idHere).toList(),
]);
