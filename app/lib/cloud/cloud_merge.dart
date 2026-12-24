import 'dart:convert';

import '../vault/groups.dart';
import '../vault/host_folders.dart';
import '../vault/models.dart';
import '../vault/tags.dart';
import '../vault/vault.dart';
import 'aws_signature.dart';
import 'cloud_machine.dart';

class CloudMerge {
  const CloudMerge(this.hosts, this.result);

  final List<HostEntry> hosts;
  final CloudResult result;
}

String hostIdFor(String seed, String machine) {
  final b = hmacSha256(utf8.encode(seed), machine).sublist(0, 16);
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final hex = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
  const parts = [0, 8, 12, 16, 20, 32];
  return [for (var i = 1; i < parts.length; i++) hex.substring(parts[i - 1], parts[i])].join('-');
}

bool isTagged(CloudMachine machine, String wanted) => wanted
    .split(',')
    .map((part) => part.trim().toLowerCase())
    .where((part) => part.isNotEmpty)
    .every(
      (part) => machine.labels.any(
        (l) => {l.key, '${l.key}=${l.value}', '${l.key}:${l.value}'}.any((text) => text.toLowerCase() == part),
      ),
    );

List<String> cloudTags(CloudLinkEntry link, CloudMachine machine) => [
  if (link.tags.contains(CloudTagSource.labels))
    for (final (:key, :value) in machine.labels)
      if (!key.startsWith('aws:')) value.isEmpty ? key : '$key:$value',
  if (link.tags.contains(CloudTagSource.region)) machine.region,
  if (link.tags.contains(CloudTagSource.size)) machine.size,
].fold(const [], withTag);

String cloudSubgroup(CloudLinkEntry link, CloudMachine machine) {
  final name = switch (link.subgroups) {
    CloudSubgroups.none => '',
    CloudSubgroups.region => machine.region,
    CloudSubgroups.tag =>
      machine.labels
              .where((l) => l.key.toLowerCase() == link.subgroupTag.trim().toLowerCase())
              .map((l) => l.value.isEmpty ? l.key : l.value)
              .firstOrNull ??
          '',
  };
  return canonicalGroup(name.replaceAll('/', '-'));
}

bool _isLeftOut(CloudLinkEntry link, CloudMachine machine) =>
    (!link.withStopped && !machine.running) || !isTagged(machine, link.onlyTagged);

CloudOrigin _originOf(CloudLinkEntry link, CloudMachine machine, String address, {CloudOrigin? before}) => CloudOrigin(
  linkId: link.id,
  provider: link.provider,
  machine: machine.id,
  idSeed: before?.idSeed ?? link.hostIdSeed,
  scope: machine.scope,
  name: machine.name,
  address: address,
  username: link.userFromGroup ? '' : machine.username ?? before?.username ?? '',
  tags: cloudTags(link, machine),
  subgroup: cloudSubgroup(link, machine),
  absence: _isLeftOut(link, machine) ? CloudAbsence.leftOut : null,
);

List<HostEntry> hostsOfLink(Vault vault, CloudLinkEntry link) => [
  for (final host in vault.hosts)
    if (host.cloud?.linkId == link.id) host,
];

List<HostEntry> absentHosts(Vault vault, CloudLinkEntry link) => [
  for (final host in hostsOfLink(vault, link))
    if (host.cloud!.absence != null) host,
];

List<String> seedsLeftBehind(Vault vault, CloudProvider provider) => {
  for (final host in vault.hosts)
    if (host.cloud case final origin? when origin.provider == provider && _isUnlinked(vault, origin)) origin.idSeed,
}.toList();

bool _isUnlinked(Vault vault, CloudOrigin origin) => vault.entry<CloudLinkEntry>(origin.linkId) == null;

CloudMerge? mergeMachines(
  Vault vault,
  CloudLinkEntry link,
  CloudListing listing, {
  bool bringBackDeleted = false,
  DateTime? now,
}) {
  final group = vault.entry<GroupEntry>(link.groupId);
  if (group == null) return null;
  final base = canonicalGroup(group.name);
  final known = _knownHosts(vault, link);
  final changed = <HostEntry>[];
  final listed = <String>{};
  var added = 0, updated = 0, deletedByUser = 0, withoutAddress = 0;
  for (final machine in listing.machines) {
    listed.add(machine.id);
    final address = machine.addresses[link.address];
    final host = known[machine.id];
    if (host != null) {
      final before = host.cloud!;
      final latest = _originOf(link, machine, address ?? before.address, before: before);
      final merged = _updated(host, before, latest, base);
      if (_same(host, merged)) continue;
      changed.add(merged);
      if (!_same(host.copyWith(cloud: () => null), merged.copyWith(cloud: () => null))) updated++;
      continue;
    }
    final ids = [for (final seed in link.seeds) hostIdFor(seed, machine.id)];
    final isKeptWithoutTheLink = ids.any((id) => vault.entry<HostEntry>(id) != null);
    if (isKeptWithoutTheLink || _isLeftOut(link, machine)) continue;
    if (ids.any(vault.isDeleted) && !bringBackDeleted) {
      deletedByUser++;
    } else if (address == null) {
      withoutAddress++;
    } else {
      final origin = _originOf(link, machine, address);
      changed.add(
        HostEntry(
          id: ids.first,
          name: origin.name,
          group: childPath(base, origin.subgroup),
          host: address,
          username: origin.username,
          tags: origin.tags,
          os: machine.os,
          createdAt: now ?? DateTime.now(),
          cloud: origin,
        ),
      );
      added++;
    }
  }
  final unread = {for (final p in listing.problems) p.scope}.difference(listing.read);
  for (final host in listing.read.isEmpty ? const <HostEntry>[] : hostsOfLink(vault, link)) {
    final origin = host.cloud!;
    if (listed.contains(origin.machine) || unread.contains(origin.scope)) continue;
    final absence = listing.read.contains(origin.scope) ? CloudAbsence.gone : CloudAbsence.leftOut;
    if (origin.absence != absence) changed.add(host.copyWith(cloud: () => origin.withAbsence(absence)));
  }
  return CloudMerge(
    changed,
    CloudResult(
      added: added,
      updated: updated,
      deletedByUser: deletedByUser,
      withoutAddress: withoutAddress,
      problems: listing.problems,
    ),
  );
}

Map<String, HostEntry> _knownHosts(Vault vault, CloudLinkEntry link) {
  bool wasLeftToThisLink(CloudOrigin origin) => link.formerSeeds.contains(origin.idSeed) && _isUnlinked(vault, origin);
  return {
    for (final host in vault.hosts)
      if (host.cloud case final origin? when wasLeftToThisLink(origin)) origin.machine: host,
    for (final host in hostsOfLink(vault, link)) host.cloud!.machine: host,
  };
}

HostEntry _updated(HostEntry host, CloudOrigin before, CloudOrigin latest, String base) {
  final isWhereItWasPut = canonicalGroup(host.group) == childPath(base, before.subgroup);
  final addedInCloud = latest.tags.where((tag) => !before.tags.contains(tag));
  final ownTags = {...before.ownTags, ...addedInCloud}.where(host.tags.contains).toList();
  final removedInCloud = before.tags.where((tag) => !latest.tags.contains(tag) && !ownTags.contains(tag));
  return host.copyWith(
    name: host.name == before.name ? latest.name : null,
    host: host.host == before.address ? latest.address : null,
    username: host.username == before.username ? latest.username : null,
    group: isWhereItWasPut ? childPath(base, latest.subgroup) : null,
    tags: addedInCloud.fold<List<String>>([...host.tags.where((tag) => !removedInCloud.contains(tag))], withTag),
    cloud: () => latest.withOwnTags(ownTags),
  );
}

bool _same(HostEntry a, HostEntry b) => jsonEncode(a.dataJson()) == jsonEncode(b.dataJson());
