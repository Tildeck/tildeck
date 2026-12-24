import 'dart:convert';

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
  final byPlace = {for (final e in theirs) ?_place(e): e.id};
  final byContent = {for (final e in theirs) _content(e): e.id};
  final ids = <String, String>{};
  final open = mine.toList();
  final total = open.length;

  int before;
  do {
    before = open.length;
    open.removeWhere((e) {
      final same = byPlace[_place(e)] ?? byContent[_content(_referringTo(e, ids))];
      if (same == null) return false;
      ids[e.id] = same;
      return true;
    });
  } while (open.length != before);

  for (final e in open) {
    if (taken.contains(e.id)) ids[e.id] = newId();
  }
  return EntryMerge([for (final e in open) _referringTo(e, ids)], total - open.length);
}

String? _place(VaultEntry entry) => switch (entry) {
  PreferencesEntry() => PreferencesEntry.recordType,
  KnownHostEntry(:final host, :final port) => '${KnownHostEntry.recordType} ${host.toLowerCase()}:$port',
  GroupEntry(:final name) => '${GroupEntry.recordType} ${name.trim()}',
  _ => null,
};

String _content(VaultEntry entry) {
  final data = {...entry.dataJson()};
  switch (entry) {
    case HostEntry():
      data.remove('created_at');
      data['cloud'] = entry.cloud?.toJson()?..remove('id_seed');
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
