import 'copy_between_vaults.dart' show referencesOf;
import 'entry_merge.dart';
import 'host_folders.dart';
import 'models.dart';
import 'vault.dart';

class RestoreItem {
  const RestoreItem(this.entries, {required this.isDeleted});

  final List<VaultEntry> entries;
  final bool isDeleted;

  VaultEntry get entry => entries.first;
  String get id => entry.id;
  bool get isSettings => _isSetting(entry);
}

bool _isSetting(VaultEntry entry) => entry is PreferencesEntry || entry is AppSettingEntry;

class Restoration {
  Restoration(this.vault, Iterable<VaultEntry> backup) : _backup = {for (final entry in backup) entry.id: entry} {
    final hereByPlace = {for (final entry in vault.everything) ?_place(entry): entry.id};
    for (final entry in _backup.values) {
      if (_isHere(entry.id)) continue;
      if (hereByPlace[_place(entry)] case final id?) _idHere[entry.id] = id;
    }
    final contents = {for (final entry in vault.everything) contentOf(entry)};
    final settings = <VaultEntry>[];
    for (final entry in _backup.values.where(_isOffered)) {
      final here = vault.entry<VaultEntry>(_idOf(entry.id));
      if (here == null ? contents.contains(contentOf(entry, _idOf)) : _isSame(here, entry)) continue;
      if (_isSetting(entry)) {
        settings.add(entry);
      } else {
        items.add(RestoreItem([entry], isDeleted: here == null));
      }
    }
    if (settings.isNotEmpty) items.add(RestoreItem(settings, isDeleted: false));
  }

  final Vault vault;
  final Map<String, VaultEntry> _backup;
  final _idHere = <String, String>{};
  final items = <RestoreItem>[];

  Set<String> withNeeded(Iterable<RestoreItem> chosen) {
    final ids = <String>{};
    void take(VaultEntry entry) {
      if (!ids.add(entry.id)) return;
      _neededBy(entry).where((needed) => _isOffered(needed) && !_isHere(_idOf(needed.id))).forEach(take);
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

  bool _isHere(String? id) => vault.entry<VaultEntry>(id) != null;

  bool _isSame(VaultEntry here, VaultEntry entry) {
    final told = here is HostEntry && entry is HostEntry ? entry.changedBy({'os': here.os?.name}) : entry;
    return contentOf(here) == contentOf(told, _idOf);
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
    DatabaseEntry(:final hostId) => _isHere(hostId) || _backup.containsKey(hostId),
    _ => true,
  };

  Iterable<VaultEntry> _neededBy(VaultEntry entry) => [
    for (final id in referencesOf(entry)) ?_backup[id],
    ...switch (entry) {
      HostEntry(:final group) => _groupsOf(group),
      GroupEntry(:final name) => _groupsOf(name),
      SnippetEntry(:final folder) => _backup.values.whereType<SnippetFolderEntry>().where((f) => f.name == folder),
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
  GroupEntry(:final name) => '${GroupEntry.recordType} ${canonicalGroup(name).toLowerCase()}',
  SnippetFolderEntry(:final name) => '${SnippetFolderEntry.recordType} $name',
  KnownHostEntry(:final host, :final port) => '${KnownHostEntry.recordType} ${host.toLowerCase()}:$port',
  _ => null,
};
