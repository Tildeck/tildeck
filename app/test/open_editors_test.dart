import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ui/file_editor_page.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/server_picker.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_files.dart';
import 'test_secrets.dart';

Finder byKey(String key) => find.byKey(ValueKey(key));

void main() {
  late FakeServer server;
  late FakeServer other;
  late FakeServerBrowser browser;

  setUp(() {
    server = FakeServer({'/home/deploy/app.conf': 'port=80\n', '/home/deploy/web.conf': 'host=a\n'});
    other = FakeServer({'/home/deploy/db.conf': 'user=db\n'});
    browser = FakeServerBrowser(server);
    addTearDown(browser.dispose);
  });

  Future<Vault> openVault(WidgetTester tester) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-files-ui')))!;
    addTearDown(() => dir.delete(recursive: true));
    return (await tester.runAsync(() async {
      final vault = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/v.json'));
      await vault.load();
      await vault.create(testSecret());
      await vault.put(
        HostEntry(id: 'h', name: 'Database', host: 'db.example.com', username: 'ops', password: testSecret()),
      );
      return vault;
    }))!;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(byKey(key));
    await tester.pumpAndSettle();
  }

  Future<void> edit(WidgetTester tester, String name) async {
    await tap(tester, 'rowMenu-$name');
    await tap(tester, 'action-edit');
  }

  FileEditorPageState editor(WidgetTester tester) => tester.state(find.byType(FileEditorPage));

  Future<void> open(WidgetTester tester, {TargetPlatform on = TargetPlatform.windows}) async {
    windowOf(tester, deskSize);
    final vault = await openVault(tester);
    await tester.pumpWidget(
      fakeApp(
        FilesPage(
          browser: browser,
          title: 'deploy@example.com',
          settings: DeviceSettingsStore(),
          platform: FakeFilesPlatform(phone: on == TargetPlatform.android, downloads: FakeLocalStore()),
          center: TransferCenter(),
          places: ServerPlaces(
            vault: vault,
            connect: (_) => throw UnimplementedError(),
            open: () => [(label: 'ops@db', address: 'ops@db', files: () => FakeServerBrowser(other))],
          ),
          localBrowser: on == TargetPlatform.android ? null : FakeLocalBrowser(FakeLocalStore()),
        ),
        platform: on,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'several files are open at once, in the files tab, and each keeps what was typed',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      await open(tester);
      expect(byKey('editorStrip'), findsNothing);
      await edit(tester, 'app.conf');
      expect(byKey('serverPane'), findsNothing);
      editor(tester).text.text = 'port=8080\n';
      await tester.pumpAndSettle();

      await tap(tester, 'editorStripFiles');
      expect(byKey('serverPane'), findsOneWidget);
      await edit(tester, 'web.conf');
      expect(editor(tester).text.text, 'host=a\n');
      expect(browser.unsaved, ['app.conf']);

      await tap(tester, 'editorStripFiles');
      await edit(tester, 'app.conf');
      expect(byKey('openEditor-app.conf'), findsOneWidget);
      expect(editor(tester).text.text, 'port=8080\n', reason: 'the open one is shown, not read again');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(server.textOf('/home/deploy/app.conf'), 'port=8080\n', reason: 'the shown editor has the keyboard');
      expect(browser.unsaved, isEmpty);

      await tap(tester, 'closeEditor-app.conf');
      expect(byKey('openEditor-app.conf'), findsNothing);
      expect(editor(tester).text.text, 'host=a\n');
      await tap(tester, 'closeEditor-web.conf');
      expect(byKey('editorStrip'), findsNothing);
      expect(byKey('serverPane'), findsOneWidget);
    },
  );

  testWidgets('closing an unsaved file, or showing another server in its place, asks first', (tester) async {
    await open(tester);
    await tap(tester, 'localSource');
    await tap(tester, 'source-open-ops@db');
    await edit(tester, 'db.conf');
    editor(tester).text.text = 'user=root\n';
    await tester.pumpAndSettle();
    await tap(tester, 'closeEditor-db.conf');
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(editor(tester).text.text, 'user=root\n');

    await tap(tester, 'editorStripFiles');
    await tester.tap(byKey('filesSource').first);
    await tester.pumpAndSettle();
    await tap(tester, 'source-local');
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(byKey('row-db.conf'), findsOneWidget);
    await tester.tap(byKey('filesSource').first);
    await tester.pumpAndSettle();
    await tester.tap(byKey('source-local'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('discardChanges'));
    await waitFor(tester, () => byKey('localStatus').evaluate().isNotEmpty);
    expect(byKey('editorStrip'), findsNothing);
    expect(other.textOf('/home/deploy/db.conf'), 'user=db\n');
  });

  testWidgets('Back on a tablet returns from a file to the folder, and keeps the file open', (tester) async {
    await open(tester, on: TargetPlatform.android);
    await edit(tester, 'app.conf');
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('fileEditor'),
      reason: 'the keyboard on the screen waits for a tap',
    );
    editor(tester).text.text = 'port=8080\n';
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(byKey('serverPane'), findsOneWidget);
    await tap(tester, 'openEditor-app.conf');
    expect(editor(tester).text.text, 'port=8080\n');
  });

  testWidgets('the tab of the shown file scrolls into view', (tester) async {
    final names = [for (var i = 0; i < 6; i++) 'a-service-with-a-long-name-$i.conf'];
    for (final name in names) {
      server.addFile('/home/deploy/$name', 'x');
    }
    await open(tester);
    for (final name in names) {
      await edit(tester, name);
      final strip = tester.getRect(byKey('editorStrip')), tab = tester.getRect(byKey('openEditor-$name'));
      expect((tab.left >= strip.left, tab.right <= strip.right), (true, true), reason: name);
      await tap(tester, 'editorStripFiles');
    }
  });

  testWidgets('a window made narrow keeps the open files', (tester) async {
    await open(tester);
    await edit(tester, 'app.conf');
    editor(tester).text.text = 'port=8080\n';
    await tester.pumpAndSettle();
    tester.view.physicalSize = phoneSize;
    await tester.pumpAndSettle();
    expect(editor(tester).text.text, 'port=8080\n');
    await tap(tester, 'editorStripFiles');
    expect(byKey('entry-app.conf'), findsOneWidget);
  });
}
