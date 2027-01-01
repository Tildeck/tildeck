import '../cloud/cloud_merge.dart';
import '../cloud/host_ids.dart';
import 'models.dart';
import 'vault.dart';

typedef MachinesByLink = Map<String, Set<String>>;

class CloudsAlong {
  CloudsAlong(this.from, this.target, this.links, {required this._movedHostIds, required MachinesByLink listed}) {
    for (final link in links) {
      _place(link, listed[link.id] ?? const {});
    }
  }

  final Vault from;
  final Vault target;
  final List<CloudLinkEntry> links;
  final Set<String> _movedHostIds;
  final _places = <String, ({String linkId, String seed})>{};

  final hostIds = <String, String>{};
  final origins = <String, CloudOrigin>{};
  final deletedIds = <String>[];

  void _place(CloudLinkEntry link, Set<String> listed) {
    final place = _places[link.id] = (linkId: target.newId(), seed: target.newId());
    final hosts = {
      for (final MapEntry(key: machine, value: host) in hostsByMachine(from, link).entries)
        if (host.cloud!.linkId == link.id || listed.contains(machine)) machine: host,
    };
    for (final host in {...hosts.values, ...hostsOfLink(from, link)}) {
      if (_movedHostIds.contains(host.id)) {
        origins[host.id] = host.cloud!.movedTo(linkId: place.linkId, idSeed: place.seed);
      }
    }
    for (final machine in {...listed, ...hosts.keys}) {
      final idsBefore = [for (final seed in link.seeds) hostIdFor(seed, machine)];
      final host = hosts[machine] ?? idsBefore.map(from.entry<HostEntry>).nonNulls.firstOrNull;
      final id = hostIdFor(place.seed, machine);
      if (host != null && _movedHostIds.contains(host.id) && !hostIds.containsKey(host.id)) {
        hostIds[host.id] = id;
      } else if (host != null || idsBefore.any(from.isDeleted)) {
        deletedIds.add(id);
      }
    }
  }

  List<VaultEntry> copies({required String Function(String groupId) groupIdOf}) => [
    for (final link in links) ...[
      if (from.lastCloudRefresh(link.id) case final refresh?)
        refresh.movedTo(linkId: _places[link.id]!.linkId, idSeed: _places[link.id]!.seed),
      link.movedTo(linkId: _places[link.id]!.linkId, idSeed: _places[link.id]!.seed, groupId: groupIdOf(link.groupId)),
    ],
  ];
}
