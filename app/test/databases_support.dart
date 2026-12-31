import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/server_databases.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/databases_page.dart';
import 'package:tildeck/ui/phone_look.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_database.dart';

Finder key(String name) => find.byKey(ValueKey(name));

class ShownDatabases {
  ShownDatabases(this.tester, {PersonalVault? vault, String? hostId}) {
    databases = ServerDatabases(
      server.link,
      vault: vault,
      hostId: hostId,
      accessTo: server.accessTo,
      docker: server.docker,
    );
    addTearDown(databases.dispose);
  }

  final WidgetTester tester;
  final server = FakeServer();
  late final ServerDatabases databases;
  final page = GlobalKey<DatabasesPageState>();
  final asked = <OpenDatabase>[];
  var mayClose = true;

  Future<void> show({
    Size size = const Size(1100, 700),
    String locale = 'en',
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(brightness),
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (_, child) => PhoneLook(child: child!),
        home: Scaffold(
          body: DatabasesPage(
            key: page,
            databases: databases,
            onClose: (database) async {
              asked.add(database);
              return mayClose;
            },
          ),
        ),
      ),
    );
    await databases.find();
    await tester.pumpAndSettle();
  }

  Future<void> tap(String name) async {
    await tester.tap(key(name));
    await tester.pumpAndSettle();
  }

  Future<void> open({String container = 'shop-db-1'}) async {
    await tap('container-$container');
    await tap('connectDatabase');
  }

  Future<void> type(String sql) async {
    databases.open!.sql = sql;
    await tap('showQuery');
  }
}
