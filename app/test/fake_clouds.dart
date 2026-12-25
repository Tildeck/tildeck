import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:tildeck/cloud/aws_signature.dart';
import 'package:tildeck/cloud/cloud_client.dart';

import 'test_secrets.dart';

typedef Json = Map<String, Object?>;

class FakeClouds extends http.BaseClient {
  final awsKey = AwsKey(id: testSecret(), secret: testSecret(), sessionToken: testSecret());
  final token = testSecret();
  final tokenOfOtherAccount = testSecret();
  final azureSecret = testSecret();
  final _azureToken = testSecret();

  static const tenant = '11111111-2222-4333-8444-555555555555';
  static const clientId = '22222222-2222-4333-8444-555555555555';
  static const subscription = '33333333-2222-4333-8444-555555555555';

  var now = DateTime.utc(2026, 12, 24, 10);
  var deviceClockAhead = Duration.zero;

  Map<String, String> get awsCredentials => {
    'access_key_id': awsKey.id,
    'secret_access_key': awsKey.secret,
    'session_token': awsKey.sessionToken,
  };

  Map<String, String> get azureCredentials => {
    'tenant_id': tenant,
    'client_id': clientId,
    'client_secret': azureSecret,
    'subscription_id': subscription,
  };

  final ec2 = <String, List<String>>{};
  final lightsail = <String, List<Json>>{};
  final images = <String, String>{};
  final droplets = <Json>[];
  final dropletsOfOtherAccount = <Json>[];
  final servers = <Json>[];
  final subscriptions = {subscription: 'Enabled'};
  final virtualMachines = <Json>[];
  final powerStates = <String, String>{};
  final interfaces = <Json>[];
  final publicAddresses = <Json>[];

  final regionsOff = <String>{};
  final forbidden = <String>{};
  var pageSize = 1000;
  var limitedAnswers = 0;
  Completer<void>? answersWhen;
  void Function()? afterAnswer;

  final requests = <http.Request>[];

  CloudClient connect({Duration timeout = const Duration(seconds: 5)}) =>
      CloudClient(this, timeout: timeout, waitAfterLimit: Duration.zero, clock: () => now.add(deviceClockAhead));

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final sent = request as http.Request;
    requests.add(sent);
    await answersWhen?.future;
    final (status, body) = _answer(sent);
    afterAnswer?.call();
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      request: request,
      headers: {'date': HttpDate.format(now)},
    );
  }

  (int, String) _answer(http.Request request) {
    final host = request.url.host;
    final forbiddenHere = forbidden.any('$host${request.url.path} ${request.body}'.contains);
    if (host.endsWith('.amazonaws.com')) return _aws(request, forbiddenHere);
    if (host == 'login.microsoftonline.com') return _azureLogin(request);
    if (limitedAnswers > 0) {
      limitedAnswers--;
      return (429, '{"id": "too_many_requests", "error": {"code": "rate_limit_exceeded"}}');
    }
    final wanted = host == 'management.azure.com' ? _azureToken : token;
    final isOtherAccount =
        host == 'api.digitalocean.com' && request.headers['authorization'] == 'Bearer $tokenOfOtherAccount';
    if (!isOtherAccount && request.headers['authorization'] != 'Bearer $wanted') {
      return (401, '{"id": "unauthorized", "message": "no", "error": {"code": "unauthorized", "message": "no"}}');
    }
    if (forbiddenHere) return (403, '{"id": "forbidden", "error": {"code": "AuthorizationFailed"}}');
    return switch (host) {
      'api.digitalocean.com' => _numbered(
        request,
        'droplets',
        isOtherAccount ? dropletsOfOtherAccount : droplets,
        (page, more) => {
          'meta': {'total': droplets.length},
          'links': {
            'pages': {if (more) 'next': 'https://api.digitalocean.com/v2/droplets?page=${page + 1}'},
          },
        },
      ),
      'api.hetzner.cloud' => _numbered(
        request,
        'servers',
        servers,
        (page, more) => {
          'meta': {
            'pagination': {'page': page, 'next_page': more ? page + 1 : null, 'total_entries': servers.length},
          },
        },
      ),
      'management.azure.com' => _azure(request),
      _ => throw StateError('a request to $host'),
    };
  }

  (int, String) _numbered(
    http.Request request,
    String field,
    List<Json> all,
    Json Function(int page, bool more) paging,
  ) {
    final page = int.parse(request.url.queryParameters['page']!);
    final size = min(pageSize, int.parse(request.url.queryParameters['per_page']!));
    final from = (page - 1) * size;
    return (200, jsonEncode({field: all.skip(from).take(size).toList(), ...paging(page, from + size < all.length)}));
  }

  (int, String) _aws(http.Request request, bool forbiddenHere) {
    final [service, region, ...] = request.url.host.split('.');
    final isEc2 = service == 'ec2';
    (int, String) error(String code) => isEc2
        ? (
            code == 'RequestLimitExceeded' ? 503 : 401,
            '<Response><Errors><Error><Code>$code</Code></Error></Errors></Response>',
          )
        : (400, jsonEncode({'__type': 'com.amazonaws#$code', 'message': 'no'}));
    if (limitedAnswers > 0) {
      limitedAnswers--;
      return error(isEc2 ? 'RequestLimitExceeded' : 'ThrottlingException');
    }
    final expected = signAws(
      key: awsKey,
      region: region,
      service: service,
      at: now,
      method: request.method,
      url: request.url,
      headers: {
        for (final name in ['content-type', 'x-amz-target']) name: ?request.headers[name],
      },
      body: request.body,
    )['authorization'];
    if (regionsOff.contains(region) || request.headers['authorization'] != expected) {
      return error(isEc2 ? 'AuthFailure' : 'UnrecognizedClientException');
    }
    if (forbiddenHere) return error(isEc2 ? 'UnauthorizedOperation' : 'AccessDeniedException');
    return (
      200,
      isEc2 ? _ec2(Uri.splitQueryString(request.body), region) : _lightsail(jsonDecode(request.body), region),
    );
  }

  String _ec2(Map<String, String> query, String region) {
    if (query['Action'] == 'DescribeImages') {
      final wanted = {
        for (final MapEntry(:key, :value) in query.entries)
          if (key.startsWith('Filter.1.Value.')) value,
      };
      return '<DescribeImagesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/"><imagesSet>${[for (final MapEntry(:key, :value) in images.entries)
        if (wanted.contains(key)) '<item><imageId>$key</imageId><name>$value</name></item>'].join()}</imagesSet></DescribeImagesResponse>';
    }
    final from = int.parse(query['NextToken'] ?? '0');
    final all = ec2[region] ?? const [];
    return '<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/"><reservationSet>${[for (final instance in all.skip(from).take(pageSize)) '<item><instancesSet><item>$instance</item></instancesSet></item>'].join()}</reservationSet>${from + pageSize < all.length ? '<nextToken>${from + pageSize}</nextToken>' : ''}</DescribeInstancesResponse>';
  }

  String _lightsail(Object? query, String region) {
    final from = int.parse((query as Map)['pageToken'] as String? ?? '0');
    final all = lightsail[region] ?? const [];
    return jsonEncode({
      'instances': all.skip(from).take(pageSize).toList(),
      if (from + pageSize < all.length) 'nextPageToken': '${from + pageSize}',
    });
  }

  (int, String) _azureLogin(http.Request request) {
    final sent = Uri.splitQueryString(request.body);
    final ok =
        request.url.path == '/$tenant/oauth2/v2.0/token' &&
        sent['grant_type'] == 'client_credentials' &&
        sent['client_id'] == clientId &&
        sent['client_secret'] == azureSecret &&
        sent['scope'] == 'https://management.azure.com/.default';
    return ok
        ? (200, jsonEncode({'token_type': 'Bearer', 'expires_in': 3599, 'access_token': _azureToken}))
        : (401, jsonEncode({'error': 'invalid_client', 'error_description': 'AADSTS7000215: Invalid client secret.'}));
  }

  (int, String) _azure(http.Request request) {
    final kind = request.url.path.split('/').last;
    bool isAskedFor(Json resource) => '${resource['id']}'.startsWith(request.url.path.split('/providers/').first);
    final all = switch (kind) {
      'subscriptions' => [
        for (final MapEntry(key: id, value: state) in subscriptions.entries)
          <String, Object?>{'subscriptionId': id, 'displayName': 'Work', 'state': state},
      ],
      'virtualMachines' when request.url.queryParameters['statusOnly'] == 'true' => [
        for (final MapEntry(key: id, value: state) in powerStates.entries)
          <String, Object?>{
            'id': id.toUpperCase(),
            'properties': {
              'instanceView': {
                'statuses': [
                  {'code': 'ProvisioningState/succeeded'},
                  {'code': 'PowerState/$state'},
                ],
              },
            },
          },
      ],
      'virtualMachines' => [...virtualMachines.where(isAskedFor)],
      'networkInterfaces' => [...interfaces.where(isAskedFor)],
      'publicIPAddresses' => [...publicAddresses.where(isAskedFor)],
      _ => throw StateError(kind),
    };
    final from = int.parse(request.url.queryParameters['skip'] ?? '0');
    final next = request.url.replace(queryParameters: {...request.url.queryParameters, 'skip': '${from + pageSize}'});
    return (
      200,
      jsonEncode({
        'value': all.skip(from).take(pageSize).toList(),
        if (from + pageSize < all.length) 'nextLink': '$next',
      }),
    );
  }
}

String ec2Instance(
  String id, {
  String? name,
  String state = 'running',
  String publicIp = '',
  String privateIp = '',
  String ipv6 = '',
  String dns = '',
  String image = '',
  String platform = 'Linux/UNIX',
  Map<String, String> tags = const {},
}) =>
    '<instanceId>$id</instanceId><imageId>$image</imageId>'
    '<instanceState><code>16</code><name>$state</name></instanceState>'
    '<dnsName>$dns</dnsName><instanceType>t3.micro</instanceType><platformDetails>$platform</platformDetails>'
    '${privateIp.isEmpty ? '' : '<privateIpAddress>$privateIp</privateIpAddress>'}'
    '${publicIp.isEmpty ? '' : '<ipAddress>$publicIp</ipAddress>'}'
    '<networkInterfaceSet><item><ipv6AddressesSet>'
    '${ipv6.isEmpty ? '' : '<item><ipv6Address>$ipv6</ipv6Address></item>'}'
    '</ipv6AddressesSet></item></networkInterfaceSet>'
    '<tagSet>${[
      for (final MapEntry(:key, :value) in {'Name': ?name, ...tags}.entries) '<item><key>$key</key><value>$value</value></item>',
    ].join()}</tagSet>';

Json droplet(
  int id,
  String name, {
  String publicIp = '',
  String privateIp = '',
  String ipv6 = '',
  String status = 'active',
  String region = 'fra1',
  List<String> tags = const [],
}) => {
  'id': id,
  'name': name,
  'status': status,
  'size_slug': 's-1vcpu-1gb',
  'image': {'distribution': 'Ubuntu', 'slug': 'ubuntu-24-04-x64'},
  'region': {'slug': region},
  'tags': tags,
  'networks': {
    'v4': [
      if (privateIp.isNotEmpty) {'ip_address': privateIp, 'type': 'private'},
      if (publicIp.isNotEmpty) {'ip_address': publicIp, 'type': 'public'},
    ],
    'v6': [
      if (ipv6.isNotEmpty) {'ip_address': ipv6, 'type': 'public'},
    ],
  },
};
