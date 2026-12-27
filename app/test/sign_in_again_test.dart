import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/login_prompt_dialog.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'golden_test.dart' show screen;
import 'test_secrets.dart';

void main() {
  final env = Platform.environment;
  final server = env['TILDECK_TEST_SSH_HOST'];
  final password = env['TILDECK_TEST_SSH_PASSWORD'];

  Finder byKey(String key) => find.byKey(ValueKey(key));

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 700 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<PersonalVault> open(WidgetTester tester, HostEntry host) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-signin')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      await v.put(host);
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
    await until(tester, () => byKey('host-h').evaluate().isNotEmpty);
    return vault;
  }

  testWidgets(
    'a refused password is replaced in the same tab, kept once it works, and the log shows every step',
    skip: server == null,
    (tester) async {
      final wrong = testSecret();
      final vault = await open(
        tester,
        HostEntry(
          id: 'h',
          name: 'web',
          host: server!,
          port: int.parse(env['TILDECK_TEST_SSH_PORT'] ?? '2222'),
          username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
          password: wrong,
        ),
      );
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.tap(byKey('host-h'));
      await until(
        tester,
        () => byKey('trustHostKey').evaluate().isNotEmpty || byKey('signInAgain').evaluate().isNotEmpty,
      );
      if (byKey('trustHostKey').evaluate().isNotEmpty) await tester.tap(byKey('trustHostKey'));
      await until(tester, () => byKey('signInAgain').evaluate().isNotEmpty);

      await tester.tap(byKey('connectionDetails'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(byKey('copyConnectionLog'));
      await tester.pump(const Duration(milliseconds: 300));
      for (final step in [
        'Reached the server',
        'Server software: SSH-2.0-OpenSSH',
        'Encryption: ',
        'Host key: ssh-ed25519 SHA256:',
        'Signing in with the password',
        'The server refused',
      ]) {
        expect(copied, contains(step));
      }
      expect(copied!.contains(wrong), isFalse, reason: 'the log never holds a secret');

      await tester.tap(byKey('signInAgain'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(byKey('askPassword'), password!);
      await tester.tap(byKey('saveSignIn'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(byKey('signInConnect'));
      final signingIn = vault.entry<HostEntry>('h')!;
      vault.put(HostEntry.fromJson('h', {...signingIn.dataJson(), 'notes': 'rack 4'})).ignore();
      await until(tester, () => byKey('openFiles').evaluate().isNotEmpty);
      expect(byKey('tab-0'), findsOneWidget);
      expect(byKey('tab-1'), findsNothing);
      await until(tester, () => vault.entry<HostEntry>('h')!.password == password);
      expect(vault.entry<HostEntry>('h')!.notes, 'rack 4', reason: 'it arrived while the server was asked');
      await tester.tap(find.byTooltip('Close').first);
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets('a wrong password typed for a host is not kept', skip: server == null, (tester) async {
    final vault = await open(
      tester,
      HostEntry(
        id: 'h',
        name: 'web',
        host: server!,
        port: int.parse(env['TILDECK_TEST_SSH_PORT'] ?? '2222'),
        username: '',
      ),
    );
    await tester.tap(byKey('host-h'));
    await until(tester, () => byKey('signInUsername').evaluate().isNotEmpty);
    await tester.enterText(byKey('signInUsername'), 'nobody-here');
    await tester.enterText(byKey('askPassword'), testSecret());
    await tester.tap(byKey('saveSignIn'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(byKey('signInConnect'));
    await until(tester, () => byKey('trustHostKey').evaluate().isNotEmpty);
    await tester.tap(byKey('trustHostKey'));
    await until(tester, () => byKey('signInAgain').evaluate().isNotEmpty);
    expect(vault.entry<HostEntry>('h')!.password, isNull);
    expect(vault.entry<HostEntry>('h')!.username, isEmpty);
  });

  testWidgets('a web address in a sign-in question opens, and its text can be selected', (tester) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      screen(
        'en',
        ThemeMode.light,
        Scaffold(
          body: LinkedText(
            'Go to https://login.example.com/device?x=1, and enter ABCD-1234.',
            open: (link) async {
              opened.add(link);
              return true;
            },
          ),
        ),
      ),
    );
    expect(find.byType(SelectableText), findsOneWidget);
    final span = tester.widget<SelectableText>(find.byType(SelectableText)).textSpan!;
    final link = span.children!.cast<TextSpan>().singleWhere((s) => s.recognizer != null);
    expect(link.text, 'https://login.example.com/device?x=1');
    (link.recognizer! as TapGestureRecognizer).onTap!();
    await tester.pump();
    expect(opened, [Uri.parse('https://login.example.com/device?x=1')]);
  });
}
