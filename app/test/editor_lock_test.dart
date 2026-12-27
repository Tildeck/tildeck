import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/activity.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ui/file_editor_page.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/server_picker.dart';
import 'package:tildeck/ui/vault_gate.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_files.dart';
import 'test_secrets.dart';

void main() {
  for (final (name, size, row) in [('phone', phoneSize, 'entry-app.conf'), ('desktop', deskSize, 'row-app.conf')]) {
    testWidgets('text typed on a $name but not saved is there again after a lock', (tester) async {
      windowOf(tester, size);
      final password = testSecret();
      final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-editor-lock')))!;
      addTearDown(() => dir.delete(recursive: true));
      final vault = (await tester.runAsync(() async {
        final vault = PersonalVault(
          crypto: VaultCrypto.load(),
          resolveFile: () async => File('${dir.path}/vault.json'),
        );
        await vault.load();
        await vault.create(password);
        return vault;
      }))!;
      final server = FakeServer({'/home/deploy/app.conf': 'port=80\n'});
      final browser = FakeServerBrowser(server);
      final here = FakeLocalStore();
      addTearDown(browser.dispose);
      await tester.pumpWidget(
        fakeApp(
          VaultGate(
            vault: vault,
            commonPasswords: CommonPasswords({}),
            unlocked: (_) => FilesPage(
              browser: browser,
              title: 'deploy@example.com',
              settings: DeviceSettingsStore(),
              platform: FakeFilesPlatform(phone: size == phoneSize, downloads: here),
              center: TransferCenter(),
              places: ServerPlaces(vault: vault, browse: (_) => throw UnimplementedError()),
              localBrowser: size == phoneSize ? null : FakeLocalBrowser(here),
            ),
          ),
          platform: size == phoneSize ? TargetPlatform.android : TargetPlatform.windows,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(row)));
      await tester.pumpAndSettle();

      FileEditorPageState editor() => tester.state(find.byType(FileEditorPage));
      var pings = 0;
      void count() => pings++;
      userActivity.addListener(count);
      addTearDown(() => userActivity.removeListener(count));
      editor().text.text = 'port=8080\n';
      await tester.pumpAndSettle();
      expect(pings, greaterThan(0), reason: 'typing keeps the vault open');

      Future<void> lockAndUnlock() async {
        vault.lock();
        await tester.pumpAndSettle();
        expect(find.byType(FileEditorPage), findsNothing);
        expect(find.byKey(const ValueKey('editorStrip')), findsNothing);
        await tester.runAsync(() => vault.unlock(password));
        await tester.pumpAndSettle();
      }

      await lockAndUnlock();
      expect(editor().text.text, 'port=8080\n');
      expect(find.text('app.conf *'), findsOneWidget);
      expect(browser.unsaved, ['app.conf']);

      await lockAndUnlock();
      await tester.tap(find.byKey(const ValueKey('saveFile')));
      await tester.pumpAndSettle();
      expect(server.textOf('/home/deploy/app.conf'), 'port=8080\n');
      expect(browser.unsaved, isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await lockAndUnlock();
      expect(browser.unsaved, isEmpty);
      if (size == phoneSize) expect(find.byType(FileEditorPage), findsNothing, reason: 'nothing was left unsaved');
    });
  }
}
