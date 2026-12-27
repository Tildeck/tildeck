import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/discovery/network_search.dart';
import 'package:tildeck/ui/discovery_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_search.dart';
import 'hosts_support.dart';

void main() {
  final wifi = LocalNetwork(interface: 'Wi-Fi', address: InternetAddress('192.168.1.20'));
  final lab = LocalNetwork(interface: 'Ethernet', address: InternetAddress('10.0.5.4'));

  Future<List<FakeSearch>> open(
    WidgetTester tester,
    PersonalVault vault,
    List<LocalNetwork> networks, {
    ValueChanged<HostEntry>? onConnect,
  }) async {
    tester.window(const Size(360, 900));
    final searches = <FakeSearch>[];
    await tester.pumpWidget(
      localized(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => DiscoveryPage(
                  vault: vault,
                  onConnect: onConnect,
                  findNetworks: () async => networks,
                  searchIn: (network) {
                    searches.add(FakeSearch(network));
                    return searches.last;
                  },
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return searches;
  }

  const nas = FoundServer(address: '192.168.1.7', port: 22, banner: 'SSH-2.0-OpenSSH_9.9');
  const router = FoundServer(address: '192.168.1.1', port: 2222, banner: 'SSH-2.0-dropbear');

  testWidgets('nothing is searched before the user starts, and chosen servers become hosts', (tester) async {
    final vault = await tester.vaultWith([
      const HostEntry(id: 'saved', name: 'Router', host: '192.168.1.1', port: 2222, username: ''),
    ]);
    final searches = await open(tester, vault, [wifi]);
    expect(searches, isEmpty);
    expect(byKey('discoverNetwork'), findsNothing);
    await tester.tapKey('discoverStart');
    searches.single.find([nas, router], names: {'192.168.1.7': 'nas'}, done: 253);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(byKey('discovered-192.168.1.1:2222')).onChanged, isNull);
    await tester.tapKey('discovered-192.168.1.7:22');
    await tester.scrollUntilVisible(byKey('discoverGroup'), 100, scrollable: find.byType(Scrollable).first);
    await tester.type('discoverUsername', 'admin');
    await tester.type('discoverGroup', 'Home');
    await tester.tapKey('discoverAdd');
    final added = vault.hosts.singleWhere((h) => h.id != 'saved');
    expect((added.name, added.host, added.port, added.username), ('nas', '192.168.1.7', 22, 'admin'));
    expect(added.group, 'Home');
    expect(byKey('discoverStart'), findsNothing);
  });

  testWidgets('from a new connection, a found device is connected to at once and nothing is saved', (tester) async {
    const saved = HostEntry(id: 'saved', name: 'Router', host: '192.168.1.1', port: 2222, username: 'root');
    final vault = await tester.vaultWith([saved]);
    final chosen = <HostEntry>[];
    Future<void> connect(String id) async {
      final searches = await open(tester, vault, [wifi], onConnect: chosen.add);
      await tester.tapKey('discoverStart');
      searches.single.find([nas, router], names: {'192.168.1.7': 'nas'}, done: 253);
      await tester.pumpAndSettle();
      await tester.tapKey('connect-$id');
    }

    await connect('192.168.1.7:22');
    expect((chosen.last.name, chosen.last.host, chosen.last.port), ('nas', '192.168.1.7', 22));
    expect(byKey('discoverStart'), findsNothing);
    await connect('192.168.1.1:2222');
    expect(chosen.last.id, 'saved');
    expect(vault.hosts, hasLength(1));
  });

  testWidgets('a host that is saved behind an agent is not the machine with its address in this network', (
    tester,
  ) async {
    final vault = await tester.vaultWith(const [
      RelayEntry(id: 'office', name: 'Office', agentId: 'agent-office'),
      HostEntry(id: 'saved', name: 'Far away', host: '192.168.1.7', username: 'root', proxyId: 'office'),
    ]);
    final chosen = <HostEntry>[];
    final searches = await open(tester, vault, [wifi], onConnect: chosen.add);
    await tester.tapKey('discoverStart');
    searches.single.find([nas], done: 253);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(byKey('discovered-192.168.1.7:22')).onChanged, isNotNull);
    await tester.tapKey('connect-192.168.1.7:22');
    expect((chosen.single.id == 'saved', chosen.single.host, chosen.single.proxyId), (false, '192.168.1.7', null));
  });

  testWidgets('the search can be stopped, and leaving the page stops it', (tester) async {
    final searches = await open(tester, await tester.vaultWith([]), [wifi, lab]);
    await tester.choose('discoverNetwork', '\u206610.0.5.0/24\u2069  Ethernet');
    await tester.tapKey('discoverStart');
    expect(searches.single.network.label, '10.0.5.0/24');
    await tester.tapKey('discoverStop');
    expect(searches.single.running, isFalse);
    expect(byKey('discoverNothing'), findsOneWidget);
    await tester.tapKey('discoverStart');
    expect(searches.last.running, isTrue);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(searches.last.running, isFalse);
  });

  testWidgets('without a local network the page says so', (tester) async {
    final searches = await open(tester, await tester.vaultWith([]), []);
    await tester.tapKey('discoverStart');
    expect(byKey('discoverNoNetwork'), findsOneWidget);
    expect(searches, isEmpty);
  });
}
