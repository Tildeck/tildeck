import '../vault/models.dart';
import 'cloud_client.dart';
import 'cloud_machine.dart';
import 'image_user.dart';

typedef _Json = Map<String, dynamic>;

const _login = 'login.microsoftonline.com';
const _management = 'management.azure.com';

final _guid = RegExp(r'^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$');

bool looksLikeAzureId(String text) => _guid.hasMatch(text);

bool looksLikeAzureTenant(String text) =>
    _guid.hasMatch(text) || RegExp(r'^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$').hasMatch(text);

Future<CloudListing> listAzure(CloudClient client, CloudLinkEntry link) async {
  try {
    final token = await _token(client, link.credentials);
    if (link.credentials['subscription_id'] case final chosen?) {
      return CloudListing(machines: await _machinesOf(client, token, chosen), read: {_allRead, chosen});
    }
    final subscriptions = await _subscriptions(client, token);
    if (subscriptions.isEmpty) return const CloudListing(problems: [CloudProblem(CloudProblemKind.noPermission)]);
    final machines = <CloudMachine>[];
    final read = <String>{};
    final problems = <CloudProblem>[];
    Future<void> readOne(String subscription) async {
      try {
        machines.addAll(await _machinesOf(client, token, subscription));
        read.add(subscription);
      } on CloudFailure catch (failure) {
        problems.add(failure.at(subscription));
      } on TypeError {
        problems.add(CloudProblem(CloudProblemKind.unexpected, scope: subscription));
      }
    }

    await Future.wait(subscriptions.map(readOne));
    return CloudListing(machines: machines, read: {...read, if (problems.isEmpty) _allRead}, problems: problems);
  } on CloudFailure catch (failure) {
    return CloudListing(problems: [failure.at('')]);
  }
}

const _allRead = '';

Future<List<String>> _subscriptions(CloudClient client, String token) async => [
  for (final subscription in await _all(
    client,
    token,
    Uri.https(_management, '/subscriptions', {'api-version': '2022-12-01'}),
  ))
    if (subscription['subscriptionId'] case final String id
        when looksLikeAzureId(id) && !const {'Disabled', 'Deleted'}.contains(subscription['state']))
      id,
];

Future<List<CloudMachine>> _machinesOf(CloudClient client, String token, String subscription) async {
  Future<List<_Json>> all(String kind, String version, [Map<String, String> more = const {}]) => _all(
    client,
    token,
    Uri.https(_management, '/subscriptions/$subscription/providers/$kind', {'api-version': version, ...more}),
  );
  const compute = '2025-04-01', network = '2024-05-01';
  final [machines, states, interfaces, publicAddresses] = await Future.wait([
    all('Microsoft.Compute/virtualMachines', compute),
    all('Microsoft.Compute/virtualMachines', compute, {'statusOnly': 'true'}),
    all('Microsoft.Network/networkInterfaces', network),
    all('Microsoft.Network/publicIPAddresses', network),
  ]);
  final stateOf = {for (final state in states) _idOf(state): _powerState(state)};
  final interfaceOf = {for (final i in interfaces) _idOf(i): i};
  final publicAddressOf = {for (final a in publicAddresses) _idOf(a): a};
  return [
    for (final machine in machines)
      _machine(
        machine,
        scope: subscription,
        state: stateOf[_idOf(machine)],
        addresses: _addresses(machine, interfaceOf, publicAddressOf),
      ),
  ];
}

String _idOf(Object? resource) => ((resource as Map?)?['id'] as String? ?? '').toLowerCase();

_Json _propertiesOf(Object? resource) =>
    ((resource as Map?)?['properties'] as Map? ?? const {}).cast<String, dynamic>();

Future<String> _token(CloudClient client, Map<String, String> credentials) async {
  final answer = await client.send(
    'POST',
    Uri.https(_login, '/${credentials['tenant_id']}/oauth2/v2.0/token'),
    headers: const {'content-type': 'application/x-www-form-urlencoded'},
    body: Uri(
      queryParameters: {
        'grant_type': 'client_credentials',
        'client_id': credentials['client_id'],
        'client_secret': credentials['client_secret'],
        'scope': 'https://$_management/.default',
      },
    ).query,
  );
  final json = answer.json;
  if (json['access_token'] case final String token when answer.ok) return token;
  final description = json['error_description'] as String? ?? '';
  final code = RegExp(r'AADSTS\d+').firstMatch(description)?[0] ?? json['error'] as String? ?? '';
  const secretExpired = 'AADSTS7000222';
  throw switch (code) {
    secretExpired => CloudFailure(CloudProblemKind.expired, code: code),
    _ when answer.status == 400 || answer.status == 401 => CloudFailure(CloudProblemKind.wrongKey, code: code),
    _ => failureOf(answer.status, code),
  };
}

Future<List<_Json>> _all(CloudClient client, String token, Uri first) async {
  final found = <_Json>[];
  var next = first;
  for (var page = 1; ; page++) {
    failWhenEndless(page);
    if (next.host != _management) throw const CloudFailure(CloudProblemKind.unexpected, code: 'nextLink');
    final answer = await client.send('GET', next, headers: {'authorization': 'Bearer $token'});
    if (!answer.ok) throw failureOf(answer.status, _errorCode(answer));
    final json = answer.json;
    found.addAll((json['value'] as List? ?? const []).cast<_Json>());
    final link = json['nextLink'] as String? ?? '';
    if (link.isEmpty) return found;
    next = Uri.tryParse(link) ?? (throw const CloudFailure(CloudProblemKind.unexpected, code: 'nextLink'));
  }
}

String _errorCode(CloudAnswer answer) {
  try {
    return (answer.json['error'] as Map?)?['code'] as String? ?? '';
  } on CloudFailure {
    return '';
  }
}

String? _powerState(_Json machine) =>
    ((_propertiesOf(machine)['instanceView'] as Map?)?['statuses'] as List? ?? const [])
        .map((s) => (s as Map)['code'] as String? ?? '')
        .where((code) => code.startsWith('PowerState/'))
        .map((code) => code.split('/').last)
        .firstOrNull;

Map<CloudAddress, String> _addresses(
  _Json machine,
  Map<String, _Json> interfaceOf,
  Map<String, _Json> publicAddressOf,
) {
  bool isPrimary(Object? item) => _propertiesOf(item)['primary'] == true;
  List<Object?> primaryFirst(Object? items) {
    final all = items as List? ?? const [];
    return [...all.where(isPrimary), ...all.where((i) => !isPrimary(i))];
  }

  final addresses = <CloudAddress, String>{};
  void keep(CloudAddress kind, Object? value) {
    if (value is String && value.isNotEmpty) addresses.putIfAbsent(kind, () => value);
  }

  for (final reference in primaryFirst((_propertiesOf(machine)['networkProfile'] as Map?)?['networkInterfaces'])) {
    for (final configuration in primaryFirst(_propertiesOf(interfaceOf[_idOf(reference)])['ipConfigurations'])) {
      final properties = _propertiesOf(configuration);
      final public = _propertiesOf(publicAddressOf[_idOf(properties['publicIPAddress'])]);
      final isIpv6 = public['publicIPAddressVersion'] == 'IPv6';
      keep(isIpv6 ? CloudAddress.ipv6 : CloudAddress.publicIp, public['ipAddress']);
      keep(CloudAddress.dnsName, (public['dnsSettings'] as Map?)?['fqdn']);
      if (properties['privateIPAddressVersion'] != 'IPv6') keep(CloudAddress.privateIp, properties['privateIPAddress']);
    }
  }
  return addresses;
}

CloudMachine _machine(
  _Json machine, {
  required String scope,
  required String? state,
  required Map<CloudAddress, String> addresses,
}) {
  final properties = _propertiesOf(machine);
  final storage = properties['storageProfile'] as Map?;
  final image = storage?['imageReference'] as Map?;
  final isWindows = (storage?['osDisk'] as Map?)?['osType'] == 'Windows';
  return CloudMachine(
    id: _idOf(machine),
    scope: scope,
    name: machine['name'] as String,
    region: machine['location'] as String? ?? '',
    size: (properties['hardwareProfile'] as Map?)?['vmSize'] as String? ?? '',
    running: !const {'stopped', 'stopping', 'deallocated', 'deallocating'}.contains(state),
    addresses: addresses,
    labels: labelsOf(machine['tags'] as Map?),
    username: (properties['osProfile'] as Map?)?['adminUsername'] as String? ?? '',
    os: guessOs(isWindows ? 'windows' : '${image?['publisher']} ${image?['offer']} ${image?['sku']}'),
  );
}
