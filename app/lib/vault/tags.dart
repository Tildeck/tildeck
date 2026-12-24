import 'models.dart';
import 'vault.dart';

Map<String, int> tagCounts(Vault vault) {
  final counts = <String, int>{};
  for (final host in vault.hosts) {
    for (final tag in host.tags.toSet()) {
      counts[tag] = (counts[tag] ?? 0) + 1;
    }
  }
  final names = counts.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return {for (final name in names) name: counts[name]!};
}

List<String> withTag(List<String> tags, String added) =>
    added.isEmpty || tags.any((t) => t.toLowerCase() == added.toLowerCase()) ? tags : [...tags, added];

Future<void> renameTag(Vault vault, String from, String to) => vault.putAll([
  for (final host in vault.hosts)
    if (host.tags.contains(from))
      host.copyWith(tags: [for (final tag in host.tags) tag == from ? to : tag].fold<List<String>>([], withTag)),
]);

Future<List<HostEntry>> deleteTag(Vault vault, String tag) async {
  final before = [
    for (final host in vault.hosts)
      if (host.tags.contains(tag)) host,
  ];
  await vault.putAll([
    for (final host in before) host.copyWith(tags: [...host.tags.where((t) => t != tag)]),
  ]);
  return before;
}
