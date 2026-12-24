import 'dart:convert';

import 'package:xml/xml.dart';

import '../vault/models.dart';
import 'aws_signature.dart';
import 'cloud_client.dart';
import 'cloud_machine.dart';
import 'image_user.dart';

const awsRegions = [
  'us-east-1',
  'us-east-2',
  'us-west-1',
  'us-west-2',
  'af-south-1',
  'ap-east-1',
  'ap-east-2',
  'ap-northeast-1',
  'ap-northeast-2',
  'ap-northeast-3',
  'ap-south-1',
  'ap-south-2',
  'ap-southeast-1',
  'ap-southeast-2',
  'ap-southeast-3',
  'ap-southeast-4',
  'ap-southeast-5',
  'ap-southeast-6',
  'ap-southeast-7',
  'ca-central-1',
  'ca-west-1',
  'eu-central-1',
  'eu-central-2',
  'eu-north-1',
  'eu-south-1',
  'eu-south-2',
  'eu-west-1',
  'eu-west-2',
  'eu-west-3',
  'il-central-1',
  'me-central-1',
  'me-south-1',
  'mx-central-1',
  'sa-east-1',
];

const _withoutLightsail = {
  'us-west-1',
  'af-south-1',
  'ap-east-2',
  'ap-northeast-3',
  'ap-south-2',
  'ap-southeast-4',
  'ap-southeast-6',
  'ap-southeast-7',
  'ca-west-1',
  'eu-central-2',
  'eu-south-1',
  'il-central-1',
  'me-central-1',
  'me-south-1',
  'mx-central-1',
};

bool looksLikeAwsRegion(String text) => RegExp(r'^[a-z]{2}(-[a-z]+)+-\d$').hasMatch(text);

String awsScope(AwsService service, String region) => '${service.title} $region';

typedef _AwsReader = Future<_AwsMachines> Function(CloudClient client, AwsKey key, String region);
typedef _AwsMachines = ({List<CloudMachine> machines, CloudFailure? withoutImages});

Future<CloudListing> listAws(CloudClient client, CloudLinkEntry link) async {
  final key = AwsKey(
    id: link.credentials['access_key_id'] ?? '',
    secret: link.credentials['secret_access_key'] ?? '',
    sessionToken: link.credentials['session_token'] ?? '',
  );
  final readers = {
    for (final region in link.regions.where(looksLikeAwsRegion)) ...{
      if (link.services.contains(AwsService.ec2))
        awsScope(AwsService.ec2, region): (
          region,
          (CloudClient c, AwsKey k, String r) => _ec2(c, k, r, withImages: !link.userFromGroup),
        ),
      if (link.services.contains(AwsService.lightsail) && !_withoutLightsail.contains(region))
        awsScope(AwsService.lightsail, region): (region, _lightsail),
    },
  };
  final machines = <CloudMachine>[];
  final read = <String>{};
  final problems = <CloudProblem>[];
  Future<void> readScope(String scope, String region, _AwsReader reader) async {
    try {
      final found = await reader(client, key, region);
      machines.addAll(found.machines);
      read.add(scope);
      if (found.withoutImages case final failure?) {
        problems.add(CloudProblem(CloudProblemKind.imagesUnread, scope: scope, code: failure.code));
      }
    } on CloudFailure catch (failure) {
      problems.add(failure.at(scope));
    } on TypeError {
      problems.add(CloudProblem(CloudProblemKind.unexpected, scope: scope));
    }
  }

  await Future.wait([
    for (final MapEntry(key: scope, value: (region, reader)) in readers.entries) readScope(scope, region, reader),
  ]);
  if (!link.services.contains(AwsService.ec2)) {
    for (final region in link.regions.where(_withoutLightsail.contains)) {
      problems.add(CloudProblem(CloudProblemKind.regionOff, scope: awsScope(AwsService.lightsail, region)));
    }
  }
  final keyWorks = read.isNotEmpty || problems.any((p) => p.kind == CloudProblemKind.noPermission);
  return CloudListing(
    machines: machines,
    read: read,
    problems: [
      for (final p in problems)
        keyWorks && p.kind == CloudProblemKind.wrongKey
            ? CloudProblem(CloudProblemKind.regionOff, scope: p.scope, code: p.code)
            : p,
    ],
  );
}

CloudFailure _failure(int status, String code) => CloudFailure(switch (code) {
  'AuthFailure' ||
  'InvalidClientTokenId' ||
  'MissingAuthenticationToken' ||
  'SignatureDoesNotMatch' ||
  'InvalidSignatureException' ||
  'UnrecognizedClientException' ||
  'IncompleteSignature' ||
  'UnauthenticatedException' => CloudProblemKind.wrongKey,
  'UnauthorizedOperation' || 'AccessDeniedException' || 'AccessDenied' => CloudProblemKind.noPermission,
  'RequestLimitExceeded' ||
  'Throttling' ||
  'ThrottlingException' ||
  'TooManyRequestsException' => CloudProblemKind.limit,
  'OptInRequired' || 'RegionSetupInProgressException' => CloudProblemKind.regionOff,
  'RequestExpired' || 'ExpiredTokenException' || 'ExpiredToken' => CloudProblemKind.expired,
  _ => failureOf(status, code).kind,
}, code: code.isEmpty ? 'HTTP $status' : code);

const _signatureFailures = {CloudProblemKind.wrongKey, CloudProblemKind.expired};

Future<CloudAnswer> _call(
  CloudClient client,
  AwsKey key, {
  required String service,
  required String region,
  required Map<String, String> headers,
  required String body,
  required String Function(CloudAnswer answer) errorCode,
}) async {
  final suffix = region.startsWith('cn-') ? 'amazonaws.com.cn' : 'amazonaws.com';
  final url = Uri.https('$service.$region.$suffix', '/');
  const tries = 3;
  for (var attempt = 1; ;) {
    final signedAt = client.now;
    final answer = await client.send(
      'POST',
      url,
      body: body,
      headers: signAws(
        key: key,
        region: region,
        service: service,
        at: signedAt,
        method: 'POST',
        url: url,
        headers: headers,
        body: body,
      ),
    );
    if (answer.ok) return answer;
    final failure = _failure(answer.status, errorCode(answer));
    if (_signatureFailures.contains(failure.kind) &&
        client.correctClock(signedAt: signedAt, serverTime: answer.sentAt)) {
      continue;
    }
    if (failure.kind != CloudProblemKind.limit || attempt == tries) throw failure;
    await client.untilCancelled(Future<void>.delayed(client.waitAfterLimit * attempt++));
  }
}

Future<XmlElement> _callEc2(CloudClient client, AwsKey key, String region, Map<String, String> parameters) async {
  final answer = await _call(
    client,
    key,
    service: 'ec2',
    region: region,
    headers: const {'content-type': 'application/x-www-form-urlencoded; charset=utf-8'},
    body: Uri(queryParameters: {...parameters, 'Version': '2016-11-15'}).query,
    errorCode: (answer) =>
        _xml(answer)?.descendantElements.where((e) => e.localName == 'Code').firstOrNull?.innerText ?? '',
  );
  return _xml(answer) ?? (throw const CloudFailure(CloudProblemKind.unexpected));
}

XmlElement? _xml(CloudAnswer answer) {
  try {
    return XmlDocument.parse(answer.body).rootElement;
  } on XmlException {
    return null;
  }
}

extension on XmlElement {
  XmlElement? child(String name) => childElements.where((e) => e.localName == name).firstOrNull;

  String textOf(String name) => child(name)?.innerText.trim() ?? '';

  Iterable<XmlElement> itemsOf(String name) =>
      child(name)?.childElements.where((e) => e.localName == 'item') ?? const [];
}

Future<_AwsMachines> _ec2(CloudClient client, AwsKey key, String region, {required bool withImages}) async {
  final instances = <XmlElement>[];
  var next = '';
  for (var page = 1; ; page++) {
    failWhenEndless(page);
    final answer = await _callEc2(client, key, region, {
      'Action': 'DescribeInstances',
      'MaxResults': '1000',
      if (next.isNotEmpty) 'NextToken': next,
    });
    for (final reservation in answer.itemsOf('reservationSet')) {
      instances.addAll(reservation.itemsOf('instancesSet'));
    }
    next = answer.textOf('nextToken');
    if (next.isEmpty) break;
  }
  final existing = [
    for (final i in instances)
      if (!const {'terminated', 'shutting-down'}.contains(i.child('instanceState')?.textOf('name'))) i,
  ];
  var images = const <String, String>{};
  CloudFailure? withoutImages;
  if (withImages) {
    try {
      images = await _imageNames(client, key, region, {for (final i in existing) i.textOf('imageId')});
    } on CloudFailure catch (failure) {
      withoutImages = failure;
    }
  }
  return (machines: [for (final i in existing) _ec2Machine(i, region, images)], withoutImages: withoutImages);
}

Future<Map<String, String>> _imageNames(CloudClient client, AwsKey key, String region, Set<String> ids) async {
  const together = 100;
  final names = <String, String>{};
  final wanted = ids.where((id) => id.isNotEmpty).toList();
  for (var from = 0; from < wanted.length; from += together) {
    final answer = await _callEc2(client, key, region, {
      'Action': 'DescribeImages',
      'IncludeDeprecated': 'true',
      'Filter.1.Name': 'image-id',
      for (final (n, id) in wanted.skip(from).take(together).indexed) 'Filter.1.Value.${n + 1}': id,
    });
    for (final image in answer.itemsOf('imagesSet')) {
      names[image.textOf('imageId')] = image.textOf('name');
    }
  }
  return names;
}

CloudMachine _ec2Machine(XmlElement instance, String region, Map<String, String> images) {
  final labels = {for (final tag in instance.itemsOf('tagSet')) tag.textOf('key'): tag.child('value')?.innerText ?? ''};
  final id = instance.textOf('instanceId');
  final name = labels.remove('Name')?.trim() ?? '';
  final platform = instance.textOf('platformDetails');
  final imageName = images[instance.textOf('imageId')];
  final byName = guessEc2Image(imageName ?? '');
  final image = byName.username.isEmpty && platform != 'Linux/UNIX' ? guessEc2Image(platform) : byName;
  final ipv6 = instance.textOf('ipv6Address').isNotEmpty
      ? instance.textOf('ipv6Address')
      : instance
            .itemsOf('networkInterfaceSet')
            .expand((i) => i.itemsOf('ipv6AddressesSet'))
            .map((a) => a.textOf('ipv6Address'))
            .firstOrNull;
  return CloudMachine(
    id: id,
    name: name.isEmpty ? id : name,
    scope: awsScope(AwsService.ec2, region),
    region: region,
    size: instance.textOf('instanceType'),
    running: const {'pending', 'running'}.contains(instance.child('instanceState')?.textOf('name')),
    addresses: addressesOf({
      CloudAddress.publicIp: instance.textOf('ipAddress'),
      CloudAddress.privateIp: instance.textOf('privateIpAddress'),
      CloudAddress.ipv6: ipv6,
      CloudAddress.dnsName: instance.textOf('dnsName'),
    }),
    labels: labelsOf(labels),
    username: image.username.isEmpty && imageName == null ? null : image.username,
    os: image.os,
  );
}

Future<_AwsMachines> _lightsail(CloudClient client, AwsKey key, String region) async {
  final machines = <CloudMachine>[];
  var next = '';
  for (var page = 1; ; page++) {
    failWhenEndless(page);
    final answer = await _call(
      client,
      key,
      service: 'lightsail',
      region: region,
      headers: const {'content-type': 'application/x-amz-json-1.1', 'x-amz-target': 'Lightsail_20161128.GetInstances'},
      body: next.isEmpty ? '{}' : jsonEncode({'pageToken': next}),
      errorCode: _jsonErrorCode,
    );
    final json = answer.json;
    for (final instance in (json['instances'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      machines.add(_lightsailMachine(instance, region));
    }
    next = json['nextPageToken'] as String? ?? '';
    if (next.isEmpty) break;
  }
  return (machines: machines, withoutImages: null);
}

String _jsonErrorCode(CloudAnswer answer) {
  try {
    return (answer.json['__type'] as String? ?? '').split('#').last;
  } on CloudFailure {
    return '';
  }
}

CloudMachine _lightsailMachine(Map<String, dynamic> instance, String region) {
  final blueprint = '${instance['blueprintId'] ?? ''}'.replaceAll('_', ' ');
  return CloudMachine(
    id: instance['arn'] as String,
    name: instance['name'] as String,
    scope: awsScope(AwsService.lightsail, region),
    region: region,
    size: instance['bundleId'] as String? ?? '',
    running: const {'pending', 'running'}.contains((instance['state'] as Map?)?['name']),
    addresses: addressesOf({
      CloudAddress.publicIp: instance['publicIpAddress'],
      CloudAddress.privateIp: instance['privateIpAddress'],
      CloudAddress.ipv6: (instance['ipv6Addresses'] as List?)?.firstOrNull,
    }),
    labels: [
      for (final tag in (instance['tags'] as List? ?? const []).cast<Map<String, dynamic>>())
        (key: tag['key'] as String, value: tag['value'] as String? ?? ''),
    ],
    username: instance['username'] as String? ?? '',
    os: guessOs(blueprint),
  );
}
