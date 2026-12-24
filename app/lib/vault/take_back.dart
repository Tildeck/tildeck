import 'dart:convert';

import 'models.dart';
import 'vault.dart';

typedef TakeBack = Future<void> Function();

bool sameData(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

List<E> latestOf<E extends VaultEntry>(Vault vault, Iterable<E> entries) => [
  for (final entry in entries) ?vault.entry<E>(entry.id),
];

E onLatest<E extends VaultEntry>(Vault vault, E edited, {required E? opened}) {
  final latest = vault.entry<E>(edited.id);
  if (opened == null || latest == null) return edited;
  final before = opened.dataJson();
  return latest.changedBy({
        for (final MapEntry(:key, :value) in edited.dataJson().entries)
          if (!sameData(value, before[key])) key: value,
      })
      as E;
}

Future<TakeBack> changeForNow(
  Vault vault, {
  Iterable<VaultEntry> entries = const [],
  Iterable<VaultEntry> deleting = const [],
}) async {
  final deleted = latestOf(vault, deleting);
  final changed = [for (final entry in entries) (before: vault.entry<VaultEntry>(entry.id)!, after: entry)];
  await vault.putAll([for (final change in changed) change.after], deleting: [for (final entry in deleted) entry.id]);
  return () => vault.putAll([
    for (final entry in deleted)
      if (vault.entry<VaultEntry>(entry.id) == null) entry,
    for (final (:before, :after) in changed)
      if (vault.entry<VaultEntry>(after.id) case final latest?) latest.changedBy(_stillAs(after, latest, before)),
  ]);
}

Map<String, Object?> _stillAs(VaultEntry after, VaultEntry latest, VaultEntry before) {
  final now = latest.dataJson(), earlier = before.dataJson();
  return {
    for (final MapEntry(:key, :value) in after.dataJson().entries)
      if (!sameData(value, earlier[key]) && sameData(value, now[key])) key: earlier[key],
  };
}
