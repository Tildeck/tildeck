import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'account_support.dart';
import 'golden_test.dart' show loadFonts, screen, syncServices;
import 'hosts_support.dart';
import 'waits.dart';

void main() {
  setUpAll(loadFonts);
  useFakeServerForEachTest();

  Finder keyed(String key) => find.byKey(ValueKey(key));

  for (final (locale, mode, size, name) in [
    ('en', ThemeMode.light, desktopWindow, 'desktop_en_light'),
    ('he', ThemeMode.dark, desktopWindow, 'desktop_he_dark'),
    ('he', ThemeMode.light, phoneScreen, 'phone_he_light'),
  ]) {
    Future<PersonalVault> open(WidgetTester tester) async {
      tester.window(size);
      final vault = (await tester.runAsync(() async => (await registered()).$1))!.handOver();
      server.addDestination('d1', 's3.eu-central-1.example.com/vault')['kind'] = 's3';
      server.addDestination('d2', 'nas.example.com:2222/backups', error: 'backup_sign_in_refused');
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          SettingsPage(
            vault: vault,
            settings: DeviceSettingsStore(),
            sync: syncServices(vault, server),
            initial: SettingsCategory.backup,
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (keyed('settings-backup').evaluate().isNotEmpty && size == phoneScreen) {
        await tester.tap(keyed('settings-backup'));
        await tester.pumpAndSettle();
      }
      await tester.until(() => keyed('destination-d2').evaluate().isNotEmpty, 'the destinations');
      addTearDown(() => tester.pumpWidget(const SizedBox()));
      return vault;
    }

    Future<void> looksLike(String page) =>
        expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/backups_${page}_$name.png'));

    testWidgets('the destinations and adding one $name', (tester) async {
      await open(tester);
      await looksLike('destinations');
      await tester.ensureVisible(keyed('addBackupDestination'));
      await tester.tap(keyed('addBackupDestination'));
      await tester.pumpAndSettle();
      await looksLike('add');
      await tester.tap(find.text('FTP'));
      await tester.pumpAndSettle();
      await tester.tap(keyed('destinationEncryption'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(lookupAppLocalizations(Locale(locale)).backupEncryptionNone).last);
      await tester.pumpAndSettle();
      await looksLike('add_ftp');
    });

    testWidgets('what a backup brings back $name', (tester) async {
      final vault = await open(tester);
      await tester.runAsync(() async {
        await vault.putAll(const [
          GroupEntry(id: 'g', name: 'Production', username: 'deploy'),
          HostEntry(id: 'h1', name: 'Web', group: 'Production', host: 'web.example.com', username: 'deploy'),
          HostEntry(id: 'h2', name: 'Mail', host: 'mail.example.com', username: 'deploy'),
          SnippetEntry(id: 's', name: 'Disk space', command: 'df -h'),
        ]);
        server.backupFiles['f1'] = exportBackup(vault);
        await vault.putAll(
          const [HostEntry(id: 'h2', name: 'Mail', host: 'mail.example.net', username: 'deploy')],
          deleting: ['g', 'h1', 's'],
        );
      });
      await tester.ensureVisible(keyed('restoreFrom-d1'));
      await tester.tap(keyed('restoreFrom-d1'));
      await tester.until(() => keyed('backupFile-f1').evaluate().isNotEmpty, 'the backups');
      await tester.pumpAndSettle();
      await looksLike('files');
      await tester.tap(keyed('backupFile-f1'));
      await tester.until(() => keyed('restore-h1').evaluate().isNotEmpty, 'the comparison');
      await tester.pumpAndSettle();
      await tester.tap(keyed('restore-h1'));
      await tester.pumpAndSettle();
      await looksLike('compare');
    });
  }
}
