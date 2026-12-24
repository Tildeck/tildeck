import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

final _vaults = <Vault>{};

Future<Vault> newVault(List<VaultEntry> entries, {String? password}) async {
  final dir = await Directory.systemTemp.createTemp('tildeck-hosts');
  addTearDown(() => dir.delete(recursive: true));
  final vault = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
  await vault.load();
  await vault.create(password ?? testSecret());
  await vault.putAll(entries);
  _vaults.add(vault);
  addTearDown(() => _vaults.remove(vault));
  return vault;
}

HostEntry sampleHost(String id, {String? name, String group = '', List<String> tags = const []}) => HostEntry(
  id: id,
  name: name ?? id,
  group: group,
  tags: tags,
  host: '$id.example.com',
  username: 'ops',
  password: testSecret(),
);

Widget localized(Widget child, {String locale = 'en'}) => MaterialApp(
  theme: buildTheme(Brightness.light),
  locale: Locale(locale),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: child,
);

const desktopWindow = Size(1600, 1000);
const phoneScreen = Size(400, 1400);

extension HostsTester on WidgetTester {
  void window(Size size) {
    view.physicalSize = size;
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  }

  Future<Vault> vaultWith(List<VaultEntry> entries) async => (await runAsync(() => newVault(entries)))!;

  Future<List<ConnectionTarget>> showHosts(Vault vault, {bool desktop = true}) async {
    window(desktop ? desktopWindow : phoneScreen);
    final opened = <ConnectionTarget>[];
    await pumpWidget(
      localized(
        Scaffold(
          body: HostsPage(vault: vault, desktop: desktop, onConnect: opened.add),
        ),
      ),
    );
    await pumpAndSettle();
    return opened;
  }

  Future<void> tapKey(String key) async {
    await tap(find.byKey(ValueKey(key)).last);
    await saved();
  }

  Future<void> saved() async {
    await pump(const Duration(milliseconds: 20));
    for (final vault in _vaults) {
      var written = false;
      vault.putAll(const []).whenComplete(() => written = true).ignore();
      for (var i = 0; i < 1000 && !written; i++) {
        await runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await pump(const Duration(milliseconds: 5));
      }
    }
    await pumpAndSettle();
  }

  Future<void> type(String key, String text) async {
    await enterText(find.byKey(ValueKey(key)).last, text);
    await pumpAndSettle();
  }

  Future<void> choose(String field, String option) async {
    await ensureVisible(find.byKey(ValueKey(field)));
    await pumpAndSettle();
    await tap(find.byKey(ValueKey(field)));
    await pumpAndSettle();
    await tap(find.text(option).last);
    await saved();
  }

  Future<void> openPart(String part) async {
    final header = find.descendant(of: find.byKey(ValueKey(part)), matching: find.byType(ListTile)).first;
    await ensureVisible(header);
    await pumpAndSettle();
    await tap(header);
    await pumpAndSettle();
  }
}

Finder byKey(String key) => find.byKey(ValueKey(key));
