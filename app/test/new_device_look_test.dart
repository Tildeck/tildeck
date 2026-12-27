import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

void main() {
  Future<ThemePalette> lookOf(
    WidgetTester tester, {
    required bool withVault,
    DeviceSettings settings = const DeviceSettings(),
  }) async {
    final vault = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('tildeck-look');
      addTearDown(() => dir.delete(recursive: true));
      PersonalVault open() =>
          PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      if (withVault) {
        final vault = open();
        await vault.load();
        await vault.create(testSecret());
        vault.dispose();
      }
      return open();
    }))!;
    final store = DeviceSettingsStore(initial: settings);
    await tester.pumpWidget(
      TildeckApp(
        vault: vault,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        showKeyBar: false,
        settings: store,
      ),
    );
    final ready = find.byKey(ValueKey(withVault ? 'unlock' : 'startHere'));
    for (var i = 0; i < 200 && ready.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(ready, findsOneWidget);
    await tester.pumpAndSettle();
    return store.value.palette;
  }

  testWidgets('a new installation starts with Midnight', (tester) async {
    expect(await lookOf(tester, withVault: false), ThemePalette.midnight);
  });

  testWidgets('an installation with a vault and no settings file keeps Tildeck', (tester) async {
    expect(await lookOf(tester, withVault: true), ThemePalette.tildeck);
  });

  testWidgets('a look that was chosen stays when there is no vault', (tester) async {
    const chosen = DeviceSettings(palette: ThemePalette.daylight);
    expect(await lookOf(tester, withVault: false, settings: chosen), ThemePalette.daylight);
  });
}
