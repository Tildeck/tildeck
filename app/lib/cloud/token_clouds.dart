import '../vault/models.dart';
import 'cloud_client.dart';
import 'cloud_machine.dart';
import 'image_user.dart';

typedef _Json = Map<String, dynamic>;

Future<CloudListing> listDigitalOcean(CloudClient client, CloudLinkEntry link) => _listed(
  client,
  link,
  host: 'api.digitalocean.com',
  path: '/v2/droplets',
  perPage: 200,
  field: 'droplets',
  hasNext: (answer) => ((answer['links'] as Map?)?['pages'] as Map?)?['next'] != null,
  total: (answer) => (answer['meta'] as Map?)?['total'],
  errorCode: (answer) => answer['id'] as String?,
  machine: _droplet,
);

Future<CloudListing> listHetzner(CloudClient client, CloudLinkEntry link) => _listed(
  client,
  link,
  host: 'api.hetzner.cloud',
  path: '/v1/servers',
  perPage: 50,
  field: 'servers',
  hasNext: (answer) => ((answer['meta'] as Map?)?['pagination'] as Map?)?['next_page'] != null,
  total: (answer) => ((answer['meta'] as Map?)?['pagination'] as Map?)?['total_entries'],
  errorCode: (answer) => (answer['error'] as Map?)?['code'] as String?,
  machine: _hetznerServer,
);

Future<CloudListing> _listed(
  CloudClient client,
  CloudLinkEntry link, {
  required String host,
  required String path,
  required int perPage,
  required String field,
  required bool Function(_Json answer) hasNext,
  required Object? Function(_Json answer) total,
  required String? Function(_Json answer) errorCode,
  required CloudMachine? Function(_Json found) machine,
}) async {
  Future<({List<_Json> all, bool complete})> readPages() async {
    final all = <Object?, _Json>{};
    final totals = <Object?>{};
    for (var page = 1; ; page++) {
      failWhenEndless(page);
      final answer = await client.get(
        host,
        path,
        query: {'page': '$page', 'per_page': '$perPage'},
        token: link.credentials['token'] ?? '',
      );
      if (!answer.ok) throw failureOf(answer.status, _codeIn(answer, errorCode));
      final json = answer.json;
      totals.add(total(json));
      for (final found in (json[field] as List).cast<_Json>()) {
        all[found['id']] = found;
      }
      if (hasNext(json)) continue;
      final stayedTheSame = totals.length == 1 && (totals.single ?? all.length) == all.length;
      return (all: all.values.toList(), complete: page == 1 || stayedTheSame);
    }
  }

  try {
    var found = await readPages();
    const moreTries = 2;
    for (var again = 0; !found.complete && again < moreTries; again++) {
      found = await readPages();
    }
    return CloudListing(
      machines: [for (final one in found.all) ?machine(one)],
      read: {if (found.complete) ''},
      problems: [if (!found.complete) const CloudProblem(CloudProblemKind.unexpected, code: 'total')],
    );
  } on CloudFailure catch (failure) {
    return CloudListing(problems: [failure.at('')]);
  }
}

String _codeIn(CloudAnswer answer, String? Function(_Json answer) errorCode) {
  try {
    return errorCode(answer.json) ?? '';
  } on CloudFailure {
    return '';
  }
}

CloudMachine _droplet(_Json droplet) {
  final networks = droplet['networks'] as Map?;
  String? addressIn(String version, String type) => (networks?[version] as List? ?? const [])
      .cast<_Json>()
      .where((n) => n['type'] == type)
      .map((n) => n['ip_address'] as String?)
      .firstOrNull;
  final image = droplet['image'] as Map?;
  return CloudMachine(
    id: '${droplet['id']}',
    name: droplet['name'] as String,
    region: (droplet['region'] as Map?)?['slug'] as String? ?? '',
    size: droplet['size_slug'] as String? ?? '',
    running: !const {'off', 'archive'}.contains(droplet['status']),
    addresses: addressesOf({
      CloudAddress.publicIp: addressIn('v4', 'public'),
      CloudAddress.privateIp: addressIn('v4', 'private'),
      CloudAddress.ipv6: addressIn('v6', 'public'),
    }),
    labels: [for (final tag in droplet['tags'] as List? ?? const []) labelOf(tag as String)],
    username: 'root',
    os: guessOs('${image?['distribution']} ${image?['slug']}'),
  );
}

CloudMachine? _hetznerServer(_Json server) {
  if (server['status'] == 'deleting') return null;
  final public = server['public_net'] as Map?;
  final ipv4 = public?['ipv4'] as Map?;
  final ipv6 = (public?['ipv6'] as Map?)?['ip'] as String?;
  final image = server['image'] as Map?;
  return CloudMachine(
    id: '${server['id']}',
    name: server['name'] as String,
    region: (server['location'] as Map?)?['name'] as String? ?? '',
    size: (server['server_type'] as Map?)?['name'] as String? ?? '',
    running: !const {'off', 'stopping'}.contains(server['status']),
    addresses: addressesOf({
      CloudAddress.publicIp: ipv4?['ip'],
      CloudAddress.privateIp: ((server['private_net'] as List?)?.firstOrNull as Map?)?['ip'],
      CloudAddress.ipv6: ipv6 == null ? null : firstAddressIn(ipv6),
      CloudAddress.dnsName: ipv4?['dns_ptr'],
    }),
    labels: labelsOf(server['labels'] as Map?),
    username: 'root',
    os: guessOs('${image?['os_flavor']} ${image?['name']}'),
  );
}

String firstAddressIn(String network) {
  final address = network.split('/').first;
  return address.endsWith('::') ? '${address}1' : address;
}
