import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/database/server_databases.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/vault/models.dart';

import 'databases_support.dart';
import 'hosts_support.dart' show HostsTester, sampleHost;
import 'shared_vault_ui_support.dart';
import 'test_secrets.dart';

DatabaseEntry _database({String? password}) => DatabaseEntry(
  id: 'shop',
  hostId: 'web',
  kind: DatabaseKind.postgres,
  port: 5432,
  username: 'app',
  password: password,
  database: 'shop',
);

void main() {
  final web = sampleHost('web');

  testWidgets('a database behind a shared host is saved only when asked, and then for the whole team', (tester) async {
    final dana = await tester.withSharedVault([web]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web));
    await shown.show();
    await shown.tap('container-shop-db-1');
    expect(tester.widget<CheckboxListTile>(key('saveDatabase')).value, isFalse);
    expect(find.textContaining('Save in \u2068Production\u2069'), findsOneWidget);
    await shown.tap('saveDatabase');
    await tester.tapKey('connectDatabase');
    expect(dana.shared.databasesOn('web').single.username, 'shop');
    expect(dana.vault.databasesOn('web'), isEmpty);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a form that was open while its host moved to the team does not save for the team', (tester) async {
    final dana = await tester.withSharedVault([web.copyWith(name: 'moved')], personal: [sampleHost('mine')]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: 'mine');
    await shown.show();
    await shown.tap('container-shop-db-1');
    expect(tester.widget<CheckboxListTile>(key('saveDatabase')).value, isTrue);
    dana.vault.hostsMoved({'mine': dana.refTo(web)});
    await tester.runAsync(() => dana.vault.putAll(const [], deleting: ['mine']));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(key('saveDatabase')).value, isFalse);
    await tester.tapKey('connectDatabase');
    expect(dana.shared.databasesOn('web'), isEmpty);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a change to a database that the team already has is saved', (tester) async {
    final dana = await tester.withSharedVault([web, _database(password: testSecret())]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web));
    await shown.show();
    await shown.tap('savedActions-shop');
    await shown.tap('editDatabase');
    expect(tester.widget<CheckboxListTile>(key('saveDatabase')).value, isTrue);
  });

  testWidgets('another account of a container that the team has saved is not saved unasked', (tester) async {
    final dana = await tester.withSharedVault([web]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web));
    await shown.show();
    await shown.tap('container-shop-db-1');
    await shown.tap('saveDatabase');
    await tester.tapKey('connectDatabase');
    shown.databases.closeDatabase();
    await shown.databases.chooseContainer(shown.databases.containers!.firstWhere((one) => one.name == 'shop-db-1'));
    await tester.pumpAndSettle();
    expect(shown.databases.draft?.saved, isNotNull);
    expect(tester.widget<CheckboxListTile>(key('saveDatabase')).value, isFalse);
    await tester.closeWorldOf(dana);
  });

  testWidgets('a change that was open while its host moved is saved there when asked', (tester) async {
    final moved = sampleHost('moved');
    final dana = await tester.withSharedVault(
      [moved],
      personal: [
        web,
        _database(password: testSecret()),
      ],
    );
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: 'web');
    await shown.show();
    await shown.tap('savedActions-shop');
    await shown.tap('editDatabase');
    dana.vault.hostsMoved({'web': dana.refTo(moved)});
    await tester.runAsync(() => dana.vault.putAll(const [], deleting: ['web', 'shop']));
    await tester.pumpAndSettle();
    await shown.tap('saveDatabase');
    await tester.tapKey('connectDatabase');
    expect(dana.shared.databasesOn('moved').single.username, 'app');
    await tester.closeWorldOf(dana);
  });

  testWidgets('a container chosen in place of one that is gone is not saved for the team unasked', (tester) async {
    final moved = sampleHost('moved');
    final dana = await tester.withSharedVault(
      [moved],
      personal: [
        web,
        DatabaseEntry.fromJson('shop', {..._database(password: testSecret()).dataJson(), 'container': 'gone'}),
      ],
    );
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: 'web');
    await shown.show();
    await shown.tap('saved-shop');
    expect(key('databaseMoved'), findsOneWidget);
    dana.vault.hostsMoved({'web': dana.refTo(moved)});
    await tester.runAsync(() => dana.vault.putAll(const [], deleting: ['web', 'shop']));
    await tester.pumpAndSettle();
    await shown.tap('container-shop-db-1');
    expect(tester.widget<CheckboxListTile>(key('saveDatabase')).value, isFalse);
    await tester.closeWorldOf(dana);
  });

  testWidgets('whether it is saved cannot be changed while the connection is being made', (tester) async {
    final dana = await tester.withSharedVault([web]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web));
    await shown.show();
    await shown.tap('container-shop-db-1');
    bool mayChange() => tester.widget<CheckboxListTile>(key('saveDatabase')).onChanged != null;
    expect(mayChange(), isTrue);
    final connected = Completer<void>();
    shown.server.whileConnecting = () => connected.future;
    await tester.tap(key('connectDatabase'));
    await tester.pump();
    expect(mayChange(), isFalse);
    connected.complete();
    await tester.pumpAndSettle();
    expect(shown.databases.open, isNotNull);
  });

  testWidgets('a reader connects with a saved database, but does not change or delete it', (tester) async {
    final noam = await tester.withSharedVault([web, _database(password: testSecret())], role: TeamRole.reader);
    final shown = ShownDatabases(tester, vault: noam.vault, hostId: noam.refTo(web));
    await shown.show();
    expect(key('saved-shop'), findsOneWidget);
    expect(key('savedActions-shop'), findsNothing);
    await shown.tap('container-shop-db-1');
    expect(key('saveDatabase'), findsNothing);
    await shown.tap('databaseBack');
    await shown.tap('saved-shop');
    expect(shown.databases.open?.name, 'shop');
  });

  testWidgets('a saved database without its password asks for it', (tester) async {
    final dana = await tester.withSharedVault([web, _database()]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web));
    await shown.show();
    await shown.tap('saved-shop');
    expect(shown.databases.open, isNull);
    expect(tester.widget<TextFormField>(key('databaseUser')).controller!.text, 'app');
    expect(tester.widget<TextFormField>(key('databasePassword')).controller!.text, isEmpty);
  });

  testWidgets('a database whose password is blank connects at once', (tester) async {
    final dana = await tester.withSharedVault([web, _database(password: '')]);
    final shown = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web));
    await shown.show();
    await shown.tap('saved-shop');
    expect(shown.databases.open?.name, 'shop');
  });

  testWidgets('deleting a shared host deletes its databases for the team', (tester) async {
    final dana = await tester.withSharedVault([web, _database(password: testSecret())]);
    final ServerDatabases databases = ShownDatabases(tester, vault: dana.vault, hostId: dana.refTo(web)).databases;
    expect(databases.saved, hasLength(1));
    await tester.runAsync(() => dana.shared.putAll(const [], deleting: ['web']));
    expect(dana.shared.databasesOfDeletedHosts.single.id, 'shop');
    expect(databases.maySave, isFalse);
  });
}
