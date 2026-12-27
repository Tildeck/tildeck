import 'groups.dart';
import 'host_folders.dart';
import 'models.dart';
import 'vault.dart';

bool hostMatches(HostEntry host, String query) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  final haystack = [host.name, host.host, host.username, host.group, ...host.tags, host.notes].join(' ').toLowerCase();
  return words.every(haystack.contains);
}

class HostList {
  const HostList._(this.byGroup, this.groups);

  factory HostList.of(Vault vault, {String query = '', Set<String> tags = const {}, HostSort sort = HostSort.name}) {
    final filtered = query.trim().isNotEmpty || tags.isNotEmpty;
    final byGroup = <String, List<HostEntry>>{};
    for (final host in _sorted(vault, sort)) {
      if (!hostMatches(host, query) || !tags.every(host.tags.contains)) continue;
      byGroup.putIfAbsent(canonicalGroup(host.group), () => []).add(host);
    }
    return HostList._(byGroup, folderOrder([...byGroup.keys, if (!filtered) ...groupPaths(vault)]));
  }

  final Map<String, List<HostEntry>> byGroup;
  final List<String> groups;

  bool get isEmpty => byGroup.isEmpty;

  List<HostEntry> hostsIn(String group) => byGroup[group] ?? const [];

  int countUnder(String group) => hostCountUnder(group, byGroup);

  List<HostEntry> hostsUnder(String group) => [
    for (final MapEntry(:key, :value) in byGroup.entries)
      if (key == group || key.startsWith('$group/')) ...value,
  ];

  static List<HostEntry> _sorted(Vault vault, HostSort sort) {
    final hosts = vault.hosts;
    final when = switch (sort) {
      HostSort.name => null,
      HostSort.lastUsed => {for (final entry in vault.personal.history.reversed) ?entry.hostId: entry.startedAt},
      HostSort.added => {for (final h in hosts) vault.refTo(h.id): ?h.createdAt},
    };
    if (when == null) return hosts;
    int newestFirst(HostEntry a, HostEntry b) => switch ((when[vault.refTo(a.id)], when[vault.refTo(b.id)])) {
      (final x?, final y?) => y.compareTo(x),
      (null, null) => 0,
      (null, _) => 1,
      _ => -1,
    };
    final byName = {for (final (i, h) in hosts.indexed) h.id: i};
    return hosts..sort(
      (a, b) => switch (newestFirst(a, b)) {
        0 => byName[a.id]!.compareTo(byName[b.id]!),
        final order => order,
      },
    );
  }
}
