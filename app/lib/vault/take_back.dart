import 'dart:convert';

import '../terminal/keyword_highlighter.dart';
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
  return latest.changedBy(editsOnto(latest.dataJson(), before: opened.dataJson(), after: edited.dataJson())) as E;
}

Map<String, Object?> editsOnto(
  Map<String, Object?> latest, {
  required Map<String, Object?> before,
  required Map<String, Object?> after,
}) => {
  for (final MapEntry(:key, :value) in after.entries)
    if (!sameData(value, before[key]))
      key: _editedInParts.contains(key)
          ? _partsOnto(latest[key] ?? _usualWords[key], before[key] ?? _usualWords[key], value)
          : value,
};

const _usualWords = {
  'highlight_errors': KeywordRules.defaultErrors,
  'highlight_warnings': KeywordRules.defaultWarnings,
  'highlight_success': KeywordRules.defaultSuccess,
};

final _editedInParts = {'env', 'telnet', 'tags', 'targets', ..._usualWords.keys};

Object? _partsOnto(Object? latest, Object? before, Object? after) => switch ((latest, before, after)) {
  _ when sameData(latest, before) => after,
  (final Map<Object?, Object?> latest, final Map<Object?, Object?> before, final Map<Object?, Object?> after) => {
    for (final MapEntry(:key, :value) in latest.entries)
      if (after.containsKey(key) || !before.containsKey(key))
        key: sameData(after[key], before[key]) ? value : after[key],
    for (final MapEntry(:key, :value) in after.entries)
      if (!latest.containsKey(key) && !sameData(value, before[key])) key: value,
  },
  (final List<Object?> latest, final List<Object?> before, final List<Object?> after) => [
    ...latest.where((part) => after.contains(part) || !before.contains(part)),
    ...after.where((part) => !latest.contains(part) && !before.contains(part)),
  ],
  _ => after,
};

Future<TakeBack> changeForNow(
  Vault vault, {
  Iterable<VaultEntry> entries = const [],
  Iterable<VaultEntry> deleting = const [],
  Future<void> Function()? togetherWith,
}) async {
  final deleted = latestOf(vault, [...deleting, ..._goingWithTheirHosts(vault, deleting)]);
  final changed = [for (final entry in entries) (before: vault.entry<VaultEntry>(entry.id), after: entry)];
  Future<void> takeBack() => vault.putAll(
    [
      for (final entry in deleted)
        if (vault.entry<VaultEntry>(entry.id) == null) entry,
      for (final (:before, :after) in changed)
        if ((before, vault.entry<VaultEntry>(after.id)) case (final before?, final latest?))
          latest.changedBy(_stillAs(after, latest, before)),
    ],
    deleting: [
      for (final (:before, :after) in changed)
        if (before == null && sameData(vault.entry<VaultEntry>(after.id)?.dataJson(), after.dataJson())) after.id,
    ],
  );
  await vault.putAllOrNone(
    [for (final change in changed) change.after],
    deleting: [for (final entry in deleted) entry.id],
    togetherWith: togetherWith,
  );
  return takeBack;
}

Future<TakeBack> deleteFromVaults(Iterable<({Vault vault, VaultEntry entry})> places) async {
  final byVault = <Vault, List<VaultEntry>>{};
  for (final (:vault, :entry) in places) {
    (byVault[vault] ??= []).add(entry);
  }
  final takeBacks = [
    for (final MapEntry(key: vault, value: deleting) in byVault.entries) await changeForNow(vault, deleting: deleting),
  ];
  return () => Future.wait([for (final takeBack in takeBacks) takeBack()]);
}

Iterable<VaultEntry> _goingWithTheirHosts(Vault vault, Iterable<VaultEntry> deleting) {
  final hosts = {for (final host in deleting.whereType<HostEntry>()) host.id};
  return [
    ...vault.sessionLogs.where((log) => !log.note.bookmarked && hosts.contains(log.hostId)),
    for (final host in hosts) ...vault.databasesOn(host),
  ];
}

Map<String, Object?> _stillAs(VaultEntry after, VaultEntry latest, VaultEntry before) {
  final now = latest.dataJson(), earlier = before.dataJson();
  return {
    for (final MapEntry(:key, :value) in after.dataJson().entries)
      if (!sameData(value, earlier[key]) && sameData(value, now[key])) key: earlier[key],
  };
}
