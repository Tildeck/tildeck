import 'take_back.dart';
import 'vault.dart';

Map<String, int> tagCounts(Vault vault) => tagCountsIn([vault]);

Map<String, int> tagCountsIn(Iterable<Vault> vaults) {
  final counts = <String, int>{};
  for (final host in vaults.expand((vault) => vault.hosts)) {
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

Future<TakeBack> deleteTag(Vault vault, String tag) => changeForNow(
  vault,
  entries: [
    for (final host in vault.hosts)
      if (host.tags.contains(tag)) host.copyWith(tags: [...host.tags.where((t) => t != tag)]),
  ],
);
