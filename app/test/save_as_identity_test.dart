import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/host_editor_page.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/item_card.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  final password = testSecret();

  HostEntry host(String id, {String? username, String? own, ConnectionProtocol protocol = ConnectionProtocol.ssh}) =>
      HostEntry(
        id: id,
        name: id,
        host: '$id.example.com',
        username: username ?? 'ops',
        password: own ?? password,
        protocol: protocol,
      );

  Future<PersonalVault> openEditor(WidgetTester tester, List<HostEntry> hosts) async {
    final vault = await tester.vaultWith(hosts);
    tester.window(phoneScreen);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: hosts.first)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(byKey('saveAsIdentity'));
    await tester.tapKey('saveAsIdentity');
    return vault;
  }

  testWidgets("a host's sign-in is saved as an identity, and offered to the hosts that sign in the same way", (
    tester,
  ) async {
    final vault = await openEditor(tester, [
      host('web'),
      host('db'),
      host('other-user', username: 'root'),
      host('other-password', own: testSecret()),
      host('switch', protocol: ConnectionProtocol.telnet),
    ]);
    await tester.type('identityName', 'Operations');
    await tester.tapKey('saveIdentity');
    final identity = vault.identities.single;
    expect((identity.name, identity.username, identity.password == password), ('Operations', 'ops', true));
    expect(find.text('\u2068db\u2069'), findsOneWidget);
    await tester.tapKey('useIdentityToo');
    await tester.tapKey('saveHost');
    expect(
      {for (final h in vault.hosts) h.id: h.identityId},
      {'web': identity.id, 'db': identity.id, 'other-user': null, 'other-password': null, 'switch': null},
    );
  });

  testWidgets('leaving the other hosts alone changes only this one', (tester) async {
    final vault = await openEditor(tester, [host('web'), host('db')]);
    await tester.type('identityName', 'Operations');
    await tester.tapKey('saveIdentity');
    await tester.tap(find.text('Leave them'));
    await tester.pumpAndSettle();
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('web')!.identityId, vault.identities.single.id);
    expect(vault.entry<HostEntry>('db')!.identityId, isNull);
  });

  testWidgets('identities are found by name, username, and key', (tester) async {
    final vault = await tester.vaultWith([
      KeyEntry(id: 'k', name: 'Laptop', privateKey: testSecret()),
      const IdentityEntry(id: '1', name: 'Work', username: 'deploy', keyId: 'k'),
      const IdentityEntry(id: '2', name: 'Home', username: 'pi'),
    ]);
    tester.window(phoneScreen);
    await tester.pumpWidget(localized(IdentitiesPage(vault: vault)));
    await tester.pumpAndSettle();
    for (final (query, shown) in [
      ('home', ['Home']),
      ('DEPLOY', ['Work']),
      ('laptop', ['Work']),
      ('', ['Home', 'Work']),
      ('nothing', <String>[]),
    ]) {
      await tester.type('searchIdentities', query);
      expect([
        for (final name in ['Home', 'Work'])
          if (byKey('identity-$name').evaluate().isNotEmpty) name,
      ], shown);
    }
    expect(find.text('No matches'), findsOneWidget);
  });

  testWidgets('a list ends above the navigation buttons', (tester) async {
    late EdgeInsets padding;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(400, 800), padding: EdgeInsets.only(bottom: 48)),
        child: Builder(
          builder: (context) {
            padding = listPadding(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(padding.bottom, 24 + 48);
  });
}
