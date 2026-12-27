import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/files/line_ends.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/file_browser.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_files.dart';
import 'test_secrets.dart';

Finder byKey(String key) => find.byKey(ValueKey(key));

void main() {
  late PersonalVault vault;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> tap(WidgetTester tester, String key, {int buttons = kPrimaryButton}) async {
    await tester.tap(byKey(key), buttons: buttons);
    await settle(tester);
  }

  Future<void> openFilesBesideTerminal(WidgetTester tester) async {
    windowOf(tester, deskSize);
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-shell')))!;
    addTearDown(() => dir.delete(recursive: true));
    const nothingListens = 1;
    vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      await v.put(
        HostEntry(
          id: 'h',
          name: 'Alpha',
          host: '127.0.0.1',
          port: nothingListens,
          username: 'ops',
          password: testSecret(),
        ),
      );
      return v;
    }))!;
    await tester.pumpWidget(
      TildeckApp(
        vault: vault,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        showKeyBar: false,
        initialLocale: const Locale('en'),
      ),
    );
    await settle(tester);
    await tap(tester, 'host-h');
    await tap(tester, 'nav-hosts');
    await tap(tester, 'host-h', buttons: kSecondaryButton);
    await tap(tester, 'hostFiles');
  }

  testWidgets('files dragged over a files tab do not reach the terminal behind it', (tester) async {
    await openFilesBesideTerminal(tester);
    expect(byKey('filesRetry'), findsOneWidget);
    Future<void> send(String method, Object arguments) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'desktop_drop',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
    final hint = find.byKey(const ValueKey('dropHint'), skipOffstage: false);
    await send('entered', [800.0, 400.0]);
    await settle(tester);
    expect(hint, findsNothing);
    await send('exited', <double>[]);
    await tap(tester, 'tab-0');
    await send('entered', [800.0, 400.0]);
    await settle(tester);
    expect(hint, findsOneWidget, reason: 'the terminal in sight does take them');
    await send('exited', <double>[]);
    await settle(tester);
  });

  testWidgets('transfers show on every other page, and go on when the files close and the vault locks', (tester) async {
    final center = TransferCenter.instance;
    addTearDown(center.clearEnded);
    final server = FakeServer()..writesWaitFor = Completer();
    final here = FakeLocalStore({'/me/a.txt': 'a'});
    await openFilesBesideTerminal(tester);
    final transfer = center.copy([here.entries['/me/a.txt']!], from: here, to: server, folder: '/home/deploy').single;
    await settle(tester);
    expect(byKey('transferStrip'), findsNothing, reason: 'the files list them already');
    await tap(tester, 'tab-0');
    expect(byKey('transferStrip'), findsOneWidget);
    await tap(tester, 'tab-1', buttons: kMiddleMouseButton);
    expect(byKey('tab-1'), findsNothing);
    vault.lock();
    await settle(tester);
    expect(transfer.state, TransferState.running);
    server.writesWaitFor!.complete();
    await settle(tester);
    expect(transfer.state, TransferState.done);
    expect(server.textOf('/home/deploy/a.txt'), 'a');
  });

  testWidgets('closing the app asks about unsaved text, and leaves no partial files behind', (tester) async {
    final center = TransferCenter.instance;
    addTearDown(center.clearEnded);
    final server = FakeServer()
      ..writesWaitFor = Completer()
      ..writesUntilGate = 1;
    final here = FakeLocalStore({'/me/a.txt': 'a' * 4000});
    await openFilesBesideTerminal(tester);
    final transfer = center.copy([here.entries['/me/a.txt']!], from: here, to: server, folder: '/home/deploy').single;
    await settle(tester);
    center.pause(transfer);
    await settle(tester);
    expect(server.namesIn('/home/deploy').single, endsWith('.part'));

    final file = EditedFile(path: '/home/deploy/app.conf', text: '', lineEnds: LineEnds.of(''));
    final browser = tester.widget<FilesPage>(find.byType(FilesPage)).browser..editing.add(file);
    await tap(tester, 'tab-1', buttons: kMiddleMouseButton);
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await settle(tester);
    expect(byKey('tab-1'), findsOneWidget);

    final asked = tester.binding.handleRequestAppExit();
    await settle(tester);
    expect(find.textContaining('app.conf'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await settle(tester);
    expect(await asked, AppExitResponse.cancel);
    expect(server.namesIn('/home/deploy'), hasLength(1), reason: 'nothing was given up');

    browser.editing.clear();
    final leaving = tester.binding.handleRequestAppExit();
    await settle(tester);
    await tap(tester, 'confirmClose');
    expect(await leaving, AppExitResponse.exit);
    expect(server.namesIn('/home/deploy'), isEmpty);
  });
}
