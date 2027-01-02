import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ui/account_page.dart' show SyncServices;
import 'package:tildeck/ui/server_backups.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';

import 'account_support.dart';
import 'hosts_support.dart' show HostsTester, localized, phoneScreen;
import 'test_secrets.dart';
import 'waits.dart';

Finder keyed(String key) => find.byKey(ValueKey(key));

void main() {
  useFakeServerForEachTest();

  final t = lookupAppLocalizations(const Locale('en'));

  Future<Device> open(WidgetTester tester, {String locale = 'en'}) async {
    final device = (await tester.runAsync(() async => (await registered()).$1))!..handOver();
    tester.window(phoneScreen);
    final services = SyncServices(
      vault: device.vault,
      engine: device.engine,
      accounts: device.accounts,
      checker: ServerChecker(client: server.client),
      commonPasswords: CommonPasswords({}),
    );
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: SingleChildScrollView(child: ServerBackups(services: services)),
        ),
        locale: locale,
      ),
    );
    await tester.until(() => find.byType(CircularProgressIndicator).evaluate().isEmpty, 'the destinations');
    await tester.pumpAndSettle();
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    return device;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.scrollUntilVisible(keyed(key), 80, scrollable: find.byType(Scrollable).last);
    await tester.enterText(keyed(key), text);
    await tester.pump();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(keyed('saveDestination'));
    await tester.pump();
  }

  for (final (kind, makes) in [('an older server', null), ('a server that makes no backups', false)]) {
    testWidgets('$kind shows nothing', (tester) async {
      server.makesBackups = makes;
      await open(tester);
      expect(find.text(t.backupAutomatic), findsNothing);
    });
  }

  testWidgets('destinations say how they are, and can be removed when the server stopped', (tester) async {
    server.addDestination('d1', 'backup.example.test:vault');
    server.addDestination(
      'd2',
      'old.example.test',
      error: 'backup_sign_in_refused',
      backedUp: false,
    )['cleaning_failed'] = true;
    await open(tester);
    expect(find.textContaining('Last backup: '), findsOneWidget);
    expect(find.text(t.backupSignInRefused), findsOneWidget);
    expect(find.text(t.backupOldStay), findsOneWidget);
    expect(tester.widget<TextButton>(keyed('restoreFrom-d2')).onPressed, isNull);

    await tap(tester, keyed('keepBackups-d1'));
    await tester.enterText(keyed('newName'), '0');
    await tap(tester, keyed('confirmName'));
    expect(find.text(t.backupKeepInvalid(mostBackupsKept)), findsOneWidget);
    await tester.enterText(keyed('newName'), '7');
    await tester.pump();
    await tap(tester, keyed('confirmName'));
    await tester.until(() => find.text(t.backupKeeps(7)).evaluate().isNotEmpty, 'the new number');

    server.makesBackups = false;
    await tap(tester, keyed('removeDestination-d2'));
    await tester.tap(keyed('confirmRemoveDestination'));
    await tester.until(() => find.text(t.backupsTurnedOff).evaluate().isNotEmpty, 'the stop');
    expect(server.destinations.map((one) => one['id']), ['d1']);
    expect(keyed('addBackupDestination'), findsNothing);
    expect(keyed('restoreFrom-d1'), findsNothing);
  });

  testWidgets('an SFTP server is added after its fingerprint is accepted', (tester) async {
    await open(tester);
    await tap(tester, keyed('addBackupDestination'));
    await tap(tester, find.text('SFTP'));
    final secret = testSecret();
    await type(tester, 'destinationAddress', 'sftp.example.test');
    await type(tester, 'destinationFolder', 'backups');
    await type(tester, 'destinationUsername', 'ops');
    await type(tester, 'destinationPassword', secret);
    await type(tester, 'ownerPassword', password);
    await save(tester);
    await tester.until(() => keyed('trustHostKey').evaluate().isNotEmpty, 'the fingerprint');
    await tester.pump(const Duration(seconds: 1));
    expect(server.lastDestination, isNull);
    expect(find.textContaining(server.hostKey.fingerprint), findsOneWidget);
    await tester.tap(keyed('trustHostKey'));
    await tester.until(() => keyed('destination-d1').evaluate().isNotEmpty, 'the destination');
    final sent = server.lastDestination!;
    expect(sent['keep'], 30);
    final options = sent['options'] as Map;
    expect(options['password'] == secret, isTrue, reason: 'the password');
    expect(
      {
        for (final key in ['kind', 'host', 'port', 'folder', 'username', 'host_key']) key: options[key],
      },
      {
        'kind': 'sftp',
        'host': 'sftp.example.test',
        'port': 22,
        'folder': 'backups',
        'username': 'ops',
        'host_key': server.hostKey.line,
      },
    );
  });

  testWidgets('a refused destination says why, and a password in the open is warned about', (tester) async {
    await open(tester);
    await tap(tester, keyed('addBackupDestination'));
    await save(tester);
    expect(find.text(t.fieldRequired), findsWidgets);
    await type(tester, 'destinationAddress', 'http://s3.example.test');
    expect(keyed('passwordInTheOpen'), findsOneWidget);
    await type(tester, 'destinationAddress', 's3.example.test');
    expect(keyed('passwordInTheOpen'), findsNothing);
    await type(tester, 'destinationBucket', 'vault');
    await type(tester, 'destinationUsername', 'id');
    await tester.ensureVisible(find.text('WebDAV'));
    await tap(tester, find.text('WebDAV'));
    await type(tester, 'destinationAddress', 'https://me:word@s3.example.test');
    await save(tester);
    expect(find.text(t.backupAddressInvalid), findsOneWidget);
    await type(tester, 'destinationAddress', 's3.example.test');
    await tap(tester, find.text('S3'));
    expect(find.text('id'), findsNothing);
    await type(tester, 'destinationUsername', 'id');
    await type(tester, 'destinationPassword', testSecret());
    await type(tester, 'ownerPassword', password);
    server.refusesDestination = 'backup_sign_in_refused';
    await save(tester);
    await tester.until(() => find.text(t.backupSignInRefused).evaluate().isNotEmpty, 'the reason');
    server.refusesDestination = null;
    await save(tester);
    await tester.until(() => keyed('destination-d1').evaluate().isNotEmpty, 'the destination');
    expect((server.lastDestination!['options'] as Map)['endpoint'], 'https://s3.example.test');
  });

  for (final locale in ['en', 'he']) {
    testWidgets('a backup shows what is missing and brings the chosen entries back ($locale)', (tester) async {
      final t = lookupAppLocalizations(Locale(locale));
      server.addDestination('d1', 'backup.example.test');
      final device = await open(tester, locale: locale);
      final vault = device.vault;
      await tester.runAsync(() async {
        await vault.putAll(const [
          GroupEntry(id: 'g', name: 'Work', username: 'ops'),
          HostEntry(id: 'h1', name: 'Shop', group: 'Work', host: 'shop.example.test', username: 'ops'),
          HostEntry(id: 'h2', name: 'Mail', host: 'mail.example.test', username: 'ops'),
        ]);
        server.backupFiles['f1'] = exportBackup(vault);
        await vault.putAll(const [], deleting: ['g', 'h1', 'h2']);
      });
      await tap(tester, keyed('restoreFrom-d1'));
      await tester.until(() => keyed('backupFile-f1').evaluate().isNotEmpty, 'the backups');
      await tester.tap(keyed('backupFile-f1'));
      await tester.until(() => keyed('restore-h1').evaluate().isNotEmpty, 'the comparison');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(keyed('restoreChosen')).onPressed, isNull);
      await tap(tester, keyed('restore-h1'));
      expect(tester.widget<CheckboxListTile>(keyed('restore-g')).value, isTrue);
      expect(find.text(t.backupNeeded), findsOneWidget);
      await tester.runAsync(
        () => vault.put(const HostEntry(id: 'h1', name: 'Shop 2', host: 'shop.example.test', username: 'ops')),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(keyed('restore-h1')).value, isFalse);
      await tap(tester, keyed('restore-h1'));
      await tester.tap(keyed('restoreChosen'));
      await tester.until(() => find.text(t.backupRestored(2)).evaluate().isNotEmpty, 'the result');
      expect({for (final entry in vault.hosts) entry.name}, {'Database', 'Shop'});
      await tester.pumpAndSettle();
      expect(keyed('restore-h1'), findsNothing);
      expect(keyed('restore-h2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a backup that is gone says so, and locking hides what was opened', (tester) async {
    server.addDestination('d1', 'backup.example.test');
    final device = await open(tester);
    server.backupFiles['f1'] = '{}';
    await tap(tester, keyed('restoreFrom-d1'));
    await tester.until(() => keyed('backupFile-f1').evaluate().isNotEmpty, 'the backups');
    await tester.tap(keyed('backupFile-f1'));
    await tester.until(() => find.text(t.backupNotABackup).evaluate().isNotEmpty, 'the problem');
    server.backupFiles.clear();
    await tester.tap(keyed('backupFile-f1'));
    await tester.until(() => find.text(t.backupFileMissing).evaluate().isNotEmpty, 'the missing file');
    device.vault.lock();
    await tester.pump();
    expect(keyed('backupFile-f1'), findsNothing);
  });
}
