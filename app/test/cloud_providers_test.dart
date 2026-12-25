import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/aws.dart';
import 'package:tildeck/cloud/azure.dart';
import 'package:tildeck/cloud/cloud_machine.dart';
import 'package:tildeck/cloud/image_user.dart';
import 'package:tildeck/cloud/token_clouds.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_clouds.dart';
import 'test_secrets.dart';

void main() {
  late FakeClouds clouds;
  setUp(() => clouds = FakeClouds());

  CloudLinkEntry link(
    CloudProvider provider, {
    Map<String, String>? credentials,
    List<String> regions = const ['eu-west-1'],
    Set<AwsService> services = const {AwsService.ec2, AwsService.lightsail},
  }) => CloudLinkEntry(
    id: 'link',
    provider: provider,
    groupId: 'group',
    hostIdSeed: 'seed',
    regions: regions,
    services: services,
    credentials:
        credentials ??
        switch (provider) {
          CloudProvider.aws => clouds.awsCredentials,
          CloudProvider.azure => clouds.azureCredentials,
          _ => {'token': clouds.token},
        },
  );

  Map<String, CloudMachine> byName(CloudListing listing) => {for (final m in listing.machines) m.name: m};
  List<(CloudProblemKind, String)> problems(CloudListing listing) => [
    for (final p in listing.problems) (p.kind, p.scope),
  ];

  group('AWS', () {
    test('reads every page of EC2 and Lightsail, with addresses, labels, state, and the user of the image', () async {
      clouds
        ..pageSize = 1
        ..images.addAll({'ami-1': 'ubuntu/images/hvm-ssd/ubuntu-noble-24.04-amd64', 'ami-2': 'al2023-ami-2023.6'})
        ..ec2['eu-west-1'] = [
          ec2Instance(
            'i-1',
            name: 'web',
            publicIp: '203.0.113.1',
            privateIp: '10.0.0.1',
            ipv6: '2001:db8::1',
            dns: 'ec2-203-0-113-1.eu-west-1.compute.amazonaws.com',
            image: 'ami-1',
            tags: {'env': 'prod', 'aws:cloudformation:stack-name': 'x'},
          ),
          ec2Instance('i-2', state: 'stopped', privateIp: '10.0.0.2', image: 'ami-2'),
          ec2Instance('i-3', state: 'terminated', image: 'ami-1'),
          ec2Instance('i-4', name: 'red', image: 'ami-gone', platform: 'Red Hat Enterprise Linux'),
        ]
        ..lightsail['eu-west-1'] = [
          {
            'arn': 'arn:aws:lightsail:eu-west-1:1:Instance/a',
            'name': 'blog',
            'blueprintId': 'wordpress',
            'bundleId': 'micro_3_0',
            'state': {'code': 16, 'name': 'running'},
            'publicIpAddress': '203.0.113.9',
            'username': 'bitnami',
            'tags': [
              {'key': 'site'},
            ],
          },
          {
            'arn': 'arn:aws:lightsail:eu-west-1:1:Instance/b',
            'name': 'off',
            'state': {'code': 80, 'name': 'stopped'},
          },
        ];
      final listing = await listAws(clouds.connect(), link(CloudProvider.aws));
      expect(listing.problems, isEmpty);
      expect(listing.read, {'EC2 eu-west-1', 'Lightsail eu-west-1'});
      final machines = byName(listing);
      expect(machines.keys, unorderedEquals(['web', 'i-2', 'red', 'blog', 'off']), reason: 'a terminated one is gone');
      final web = machines['web']!;
      expect(
        (web.id, web.region, web.running, web.username, web.os),
        ('i-1', 'eu-west-1', true, 'ubuntu', HostOs.ubuntu),
      );
      expect(web.addresses, {
        CloudAddress.publicIp: '203.0.113.1',
        CloudAddress.privateIp: '10.0.0.1',
        CloudAddress.ipv6: '2001:db8::1',
        CloudAddress.dnsName: 'ec2-203-0-113-1.eu-west-1.compute.amazonaws.com',
      });
      expect(web.labels, contains((key: 'env', value: 'prod')));
      expect((machines['i-2']!.running, machines['i-2']!.username), (false, 'ec2-user'));
      expect(machines['red']!.username, 'ec2-user', reason: 'from the platform when the image is gone');
      expect((machines['blog']!.username, machines['blog']!.running), ('bitnami', true));
      expect(machines['blog']!.labels, [(key: 'site', value: '')]);
      expect(machines['off']!.running, isFalse);
    });

    test('every request goes over https to the region that was chosen, and never carries the secret', () async {
      await listAws(clouds.connect(), link(CloudProvider.aws, regions: ['eu-west-1', 'us-east-1', 'evil.example/x']));
      expect(clouds.requests.map((r) => '${r.url}').toSet(), {
        for (final region in ['eu-west-1', 'us-east-1'])
          for (final service in ['ec2', 'lightsail']) 'https://$service.$region.amazonaws.com/',
      });
      for (final request in clouds.requests) {
        final whole = '${request.headers}${request.body}';
        expect(whole.contains(clouds.awsKey.secret), isFalse);
        expect(request.followRedirects, isFalse);
      }
    });

    test('a wrong key is told apart from a region that is turned off', () async {
      final wrong = await listAws(
        clouds.connect(),
        link(CloudProvider.aws, credentials: {'access_key_id': clouds.awsKey.id, 'secret_access_key': testSecret()}),
      );
      expect(
        problems(wrong),
        unorderedEquals([
          (CloudProblemKind.wrongKey, 'EC2 eu-west-1'),
          (CloudProblemKind.wrongKey, 'Lightsail eu-west-1'),
        ]),
      );
      clouds.regionsOff.add('il-central-1');
      final off = await listAws(
        clouds.connect(),
        link(CloudProvider.aws, regions: ['eu-west-1', 'il-central-1'], services: {AwsService.ec2}),
      );
      expect(problems(off), [(CloudProblemKind.regionOff, 'EC2 il-central-1')]);
      expect(off.read, {'EC2 eu-west-1'});
    });

    test('a missing permission stops only what needs it', () async {
      clouds
        ..ec2['eu-west-1'] = [ec2Instance('i-1', name: 'web', image: 'ami-1')]
        ..images['ami-1'] = 'debian-12-amd64'
        ..forbidden.addAll(['lightsail.', 'DescribeImages']);
      final listing = await listAws(clouds.connect(), link(CloudProvider.aws));
      expect(
        problems(listing),
        unorderedEquals([
          (CloudProblemKind.noPermission, 'Lightsail eu-west-1'),
          (CloudProblemKind.imagesUnread, 'EC2 eu-west-1'),
        ]),
      );
      expect(listing.read, {'EC2 eu-west-1'});
      expect(byName(listing)['web']!.username, isNull, reason: 'without the image there is no guess');
    });

    test('an answer that makes no sense in one service leaves the other as it was read', () async {
      clouds
        ..ec2['eu-west-1'] = [ec2Instance('i-1', name: 'web')]
        ..lightsail['eu-west-1'] = [
          {'arn': null, 'name': 'odd'},
        ];
      final listing = await listAws(clouds.connect(), link(CloudProvider.aws));
      expect(problems(listing), [(CloudProblemKind.unexpected, 'Lightsail eu-west-1')]);
      expect((listing.read.single, listing.machines.single.name), ('EC2 eu-west-1', 'web'));
    });

    test('a device whose clock is wrong signs with the time of AWS', () async {
      for (final ahead in [const Duration(hours: 3), const Duration(hours: -3)]) {
        clouds
          ..deviceClockAhead = ahead
          ..ec2['eu-west-1'] = [ec2Instance('i-1', name: 'web')];
        final listing = await listAws(clouds.connect(), link(CloudProvider.aws));
        expect(problems(listing), isEmpty);
        expect(listing.machines.single.name, 'web');
      }
    });

    test('an account that never stops sending pages counts as unread', () async {
      clouds
        ..pageSize = 1
        ..ec2['eu-west-1'] = [for (var i = 0; i < 201; i++) ec2Instance('i-$i')];
      final listing = await listAws(clouds.connect(), link(CloudProvider.aws, services: {AwsService.ec2}));
      expect(problems(listing), [(CloudProblemKind.unexpected, 'EC2 eu-west-1')]);
      expect(listing.read, isEmpty);
    });

    test('a request that hit the rate limit is tried again, then reported', () async {
      final ec2Only = link(CloudProvider.aws, services: {AwsService.ec2});
      clouds.limitedAnswers = 2;
      expect((await listAws(clouds.connect(), ec2Only)).problems, isEmpty);
      clouds.limitedAnswers = 3;
      expect(problems(await listAws(clouds.connect(), ec2Only)), [(CloudProblemKind.limit, 'EC2 eu-west-1')]);
    });
  });

  test('DigitalOcean: pages, addresses, and tags with a value', () async {
    clouds
      ..pageSize = 2
      ..droplets.addAll([
        droplet(
          1,
          'web',
          publicIp: '203.0.113.1',
          privateIp: '10.0.0.1',
          ipv6: '2001:db8::1',
          tags: ['web', 'env:prod'],
        ),
        droplet(2, 'db', privateIp: '10.0.0.2', status: 'off'),
        droplet(3, 'last'),
      ]);
    final listing = await listDigitalOcean(clouds.connect(), link(CloudProvider.digitalOcean));
    final machines = byName(listing);
    expect(machines.keys, ['web', 'db', 'last']);
    expect(machines['web']!.addresses.values, ['203.0.113.1', '10.0.0.1', '2001:db8::1']);
    expect(machines['web']!.labels, [(key: 'web', value: ''), (key: 'env', value: 'prod')]);
    expect((machines['web']!.username, machines['web']!.region, machines['web']!.os), ('root', 'fra1', HostOs.ubuntu));
    expect(machines['db']!.running, isFalse);
  });

  test('a machine deleted between two pages hides no other one', () async {
    clouds
      ..pageSize = 2
      ..droplets.addAll([for (var i = 1; i <= 5; i++) droplet(i, 'm$i')])
      ..afterAnswer = () {
        clouds
          ..afterAnswer = null
          ..droplets.removeAt(0);
      };
    final listing = await listDigitalOcean(clouds.connect(), link(CloudProvider.digitalOcean));
    expect(byName(listing).keys, ['m2', 'm3', 'm4', 'm5']);
    expect(listing.read, {''});
  });

  test('a list that keeps changing is used, but nothing is called gone because of it', () async {
    var id = 10;
    clouds
      ..pageSize = 2
      ..droplets.addAll([for (var i = 1; i <= 5; i++) droplet(i, 'm$i')])
      ..afterAnswer = () => clouds.droplets.add(droplet(id++, 'm$id'));
    final listing = await listDigitalOcean(clouds.connect(), link(CloudProvider.digitalOcean));
    expect(listing.machines, isNotEmpty);
    expect((listing.read.length, listing.problems.single.kind), (0, CloudProblemKind.unexpected));
  });

  test('Hetzner Cloud: the first address of the IPv6 network, the reverse DNS name, and labels', () async {
    Json server(int id, String name, String status) => {
      'id': id,
      'name': name,
      'status': status,
      'server_type': {'name': 'cx22'},
      'location': {'name': 'fsn1'},
      'image': {'os_flavor': 'debian', 'name': 'debian-13'},
      'labels': {'env': 'prod', 'plain': ''},
      'public_net': {
        'ipv4': {'ip': '203.0.113.1', 'dns_ptr': 'web.example.com'},
        'ipv6': {'ip': '2001:db8:1::/64'},
      },
      'private_net': [
        {'network': 1, 'ip': '10.0.0.1'},
      ],
    };
    clouds
      ..pageSize = 1
      ..servers.addAll([server(1, 'web', 'running'), server(2, 'leaving', 'deleting'), server(3, 'off', 'off')]);
    final machines = byName(await listHetzner(clouds.connect(), link(CloudProvider.hetzner)));
    expect(machines.keys, ['web', 'off']);
    expect(machines['web']!.addresses.values, ['203.0.113.1', '10.0.0.1', '2001:db8:1::1', 'web.example.com']);
    expect((machines['web']!.region, machines['web']!.size, machines['web']!.os), ('fsn1', 'cx22', HostOs.debian));
    expect(machines['off']!.running, isFalse);
  });

  group('Azure', () {
    const base = '/subscriptions/${FakeClouds.subscription}/resourceGroups/rg/providers';
    Json interface(String name, List<(String, String?)> addresses) => {
      'id': '$base/Microsoft.Network/networkInterfaces/$name',
      'properties': {
        'ipConfigurations': [
          for (final (private, public) in addresses)
            {
              'properties': {
                'primary': private == addresses.first.$1,
                'privateIPAddress': private,
                'privateIPAddressVersion': private.contains(':') ? 'IPv6' : 'IPv4',
                if (public != null) 'publicIPAddress': {'id': '$base/Microsoft.Network/publicIPAddresses/$public'},
              },
            },
        ],
      },
    };
    Json address(String name, String ip, {String? dns}) => {
      'id': '$base/Microsoft.Network/publicIPAddresses/$name',
      'properties': {
        'ipAddress': ip,
        'publicIPAddressVersion': ip.contains(':') ? 'IPv6' : 'IPv4',
        if (dns != null) 'dnsSettings': {'fqdn': dns},
      },
    };
    Json machine(String name, List<String> interfaces) => {
      'id': '$base/Microsoft.Compute/virtualMachines/$name',
      'name': name,
      'location': 'westeurope',
      'tags': {'team': 'web'},
      'properties': {
        'hardwareProfile': {'vmSize': 'Standard_B1s'},
        'osProfile': {'adminUsername': 'azureuser'},
        'storageProfile': {
          'osDisk': {'osType': 'Linux'},
          'imageReference': {'publisher': 'Canonical', 'offer': 'ubuntu-24_04-lts', 'sku': 'server'},
        },
        'networkProfile': {
          'networkInterfaces': [
            for (final i in interfaces)
              {
                'id': '$base/Microsoft.Network/networkInterfaces/${i.toUpperCase()}',
                'properties': {'primary': i == interfaces.last},
              },
          ],
        },
      },
    };

    test('joins machines, their primary interface, their public address, and their state', () async {
      clouds
        ..pageSize = 1
        ..virtualMachines.addAll([
          machine('web', ['second', 'first']),
          machine('off', ['inside']),
        ])
        ..interfaces.addAll([
          interface('second', [('10.0.0.9', 'other')]),
          interface('first', [('10.0.0.1', 'web-ip'), ('fd00::1', 'web-ip6')]),
          interface('inside', [('10.0.0.2', null)]),
        ])
        ..publicAddresses.addAll([
          address('other', '203.0.113.9'),
          address('web-ip', '203.0.113.1', dns: 'web.westeurope.cloudapp.azure.com'),
          address('web-ip6', '2001:db8::1'),
        ])
        ..powerStates['$base/Microsoft.Compute/virtualMachines/off'] = 'deallocated';
      final machines = byName(await listAzure(clouds.connect(), link(CloudProvider.azure)));
      final web = machines['web']!;
      expect(web.addresses, {
        CloudAddress.publicIp: '203.0.113.1',
        CloudAddress.privateIp: '10.0.0.1',
        CloudAddress.ipv6: '2001:db8::1',
        CloudAddress.dnsName: 'web.westeurope.cloudapp.azure.com',
      });
      expect((web.username, web.os, web.running, web.region), ('azureuser', HostOs.ubuntu, true, 'westeurope'));
      expect((machines['off']!.running, machines['off']!.addresses[CloudAddress.publicIp]), (false, null));
      expect(clouds.requests.map((r) => r.url.host).toSet(), {'login.microsoftonline.com', 'management.azure.com'});
      expect(clouds.requests.skip(1).any((r) => '${r.url}${r.headers}${r.body}'.contains(clouds.azureSecret)), isFalse);
    });

    test('without a subscription ID it reads every subscription that is on, each as a place of its own', () async {
      const second = '44444444-2222-4333-8444-555555555555';
      Json inSecond(Json resource) =>
          jsonDecode(jsonEncode(resource).replaceAll(FakeClouds.subscription, second)) as Json;
      clouds
        ..subscriptions.addAll({second: 'Enabled', '55555555-2222-4333-8444-555555555555': 'Disabled'})
        ..virtualMachines.addAll([
          machine('web', ['web']),
          inSecond(machine('db', ['db'])),
        ])
        ..interfaces.addAll([
          interface('web', [('10.0.0.1', null)]),
          inSecond(interface('db', [('10.0.0.2', null)])),
        ]);
      final all = link(CloudProvider.azure, credentials: {...clouds.azureCredentials}..remove('subscription_id'));
      final found = await listAzure(clouds.connect(), all);
      expect(
        {for (final m in found.machines) m.name: (m.scope, m.addresses[CloudAddress.privateIp])},
        {'web': (FakeClouds.subscription, '10.0.0.1'), 'db': (second, '10.0.0.2')},
      );
      expect(found.read, {'', FakeClouds.subscription, second});
      expect(found.problems, isEmpty);

      clouds.forbidden.add('$second/providers/Microsoft.Network');
      final partly = await listAzure(clouds.connect(), all);
      expect(partly.machines.single.name, 'web');
      expect(partly.read, {FakeClouds.subscription});
      expect((partly.problems.single.scope, partly.problems.single.kind), (second, CloudProblemKind.noPermission));

      clouds.subscriptions.clear();
      final none = await listAzure(clouds.connect(), all);
      expect(none.read, isEmpty);
      expect(none.problems.single.kind, CloudProblemKind.noPermission);
    });

    test('a wrong secret and a missing role are different problems', () async {
      final wrong = await listAzure(
        clouds.connect(),
        link(CloudProvider.azure, credentials: {...clouds.azureCredentials, 'client_secret': testSecret()}),
      );
      expect((wrong.problems.single.kind, wrong.problems.single.code), (CloudProblemKind.wrongKey, 'AADSTS7000215'));
      clouds.forbidden.add('networkInterfaces');
      final noRole = await listAzure(clouds.connect(), link(CloudProvider.azure));
      expect((noRole.problems.single.kind, noRole.read.length), (CloudProblemKind.noPermission, 0));
    });
  });

  test('a token that is wrong, not allowed, or over the limit', () async {
    Future<CloudProblemKind> problem([String? token]) async => (await listDigitalOcean(
      clouds.connect(),
      link(CloudProvider.digitalOcean, credentials: {'token': token ?? clouds.token}),
    )).problems.single.kind;
    expect(await problem(testSecret()), CloudProblemKind.wrongKey);
    clouds.forbidden.add('droplets');
    expect(await problem(), CloudProblemKind.noPermission);
    clouds.limitedAnswers = 1;
    expect(await problem(), CloudProblemKind.limit);
  });

  test('a server that does not answer in time is reported, and waiting can be cancelled', () async {
    clouds.answersWhen = Completer();
    final hetzner = link(CloudProvider.hetzner);
    final late = await listHetzner(clouds.connect(timeout: const Duration(milliseconds: 20)), hetzner);
    expect(late.problems.single.kind, CloudProblemKind.slow);
    final client = clouds.connect();
    final listing = expectLater(listHetzner(client, hetzner), throwsA(isA<CloudCancelled>()));
    client.cancel();
    await listing;
  });

  test("the user of AWS's images", () {
    expect(
      [
        for (final name in [
          'ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server',
          'al2023-ami-2023.6.20241121.0-kernel-6.1-x86_64',
          'amzn2-ami-kernel-5.10-hvm-2.0',
          'debian-12-amd64-20240717-1811',
          'RHEL-9.4.0_HVM-20240605',
          'CentOS Stream 9 x86_64 20240703',
          'Rocky-9-EC2-Base-9.4',
          'bitnami-wordpress-6.5-r01-debian-12',
          'Windows_Server-2022-English',
          'my-own-image',
        ])
          guessEc2Image(name).username,
      ],
      ['ubuntu', 'ec2-user', 'ec2-user', 'admin', 'ec2-user', 'ec2-user', 'rocky', 'bitnami', 'Administrator', ''],
    );
  });
}
