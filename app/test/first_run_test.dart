import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/first_run.dart';
import 'package:tildeck/ui/vault_gate.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/biometric_unlock.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'backup_test.dart' show FolderFiles;
import 'biometric_test.dart' show FakeBiometrics;
import 'test_secrets.dart';

class BrokenVault extends PersonalVault {
  BrokenVault({required super.crypto, required super.resolveFile});

  @override
  Future<bool> unlock(String password) => throw const FileSystemException('no memory');
}

void main() {
  late Directory dir;
  final password = testSecret();
  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-first-run'));
  tearDown(() => dir.delete(recursive: true));

  File vaultFile() => File('${dir.path}/vault.json');
  PersonalVault openVault() => PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => vaultFile());

  Future<PersonalVault> loaded(WidgetTester tester, {bool create = false, List<VaultEntry> entries = const []}) async =>
      (await tester.runAsync(() async {
        final vault = openVault();
        await vault.load();
        if (create) await vault.create(password, entries: entries);
        return vault;
      }))!;

  Widget app(Widget home) => MaterialApp(
    theme: buildTheme(Brightness.light),
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: home,
  );

  Widget gate(PersonalVault vault, {BiometricUnlock? biometrics}) => app(
    VaultGate(
      vault: vault,
      commonPasswords: CommonPasswords({}),
      biometrics: biometrics,
      unlocked: (_) => Scaffold(body: Text('open: ${vault.hosts.length} hosts')),
    ),
  );

  Finder byKey(String key) => find.byKey(ValueKey(key));

  Future<void> waitFor(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 1000; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
      if (done()) return;
    }
    fail('timed out waiting for $what');
  }

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('a new vault: the way back, a password that can be seen, and the optional first steps', (tester) async {
    phone(tester);
    final vault = await loaded(tester);
    final biometrics = BiometricUnlock(vault, FakeBiometrics(keepsKey: true));
    await tester.pumpWidget(gate(vault, biometrics: biometrics));
    await tester.pumpAndSettle();

    await tester.tap(byKey('startHere'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(byKey('startHere'), findsOneWidget, reason: 'the system back returns to the choices');
    await tester.tap(byKey('startHere'));
    await tester.pumpAndSettle();

    bool hidden() => tester
        .widget<EditableText>(find.descendant(of: byKey('masterPassword'), matching: find.byType(EditableText)))
        .obscureText;
    expect(hidden(), isTrue);
    await tester.tap(byKey('showPassword'));
    await tester.pump();
    expect(hidden(), isFalse);
    String hint() => tester.widget<Text>(byKey('passwordHint')).data!;
    await tester.enterText(byKey('masterPassword'), 'a' * 14);
    await tester.pump();
    expect(hint(), startsWith('Easy to guess'));
    await tester.enterText(byKey('masterPassword'), password);
    await tester.pump();
    expect(hint(), 'Strong');

    await tester.enterText(byKey('confirmPassword'), password);
    await tester.ensureVisible(byKey('createVault'));
    await tester.tap(byKey('createVault'));
    await waitFor(tester, () => byKey('firstStepsDone').evaluate().isNotEmpty, 'the first steps');
    await tester.pumpAndSettle();
    expect(byKey('biometricSwitch'), findsOneWidget);
    expect(byKey('firstImport'), findsOneWidget);
    expect(byKey('firstHost'), findsOneWidget);

    await tester.tap(byKey('firstStepsDone'));
    await tester.pumpAndSettle();
    expect(find.text('open: 0 hosts'), findsOneWidget);

    vault.lock();
    await tester.pumpAndSettle();
    await tester.enterText(byKey('unlockPassword'), password);
    await tester.tap(byKey('unlock'));
    await waitFor(tester, () => find.text('open: 0 hosts').evaluate().isNotEmpty, 'the vault');
    expect(byKey('firstStepsDone'), findsNothing, reason: 'the first steps show once');
  });

  testWidgets('the status bar stays readable over the light screen that creates the vault', (tester) async {
    phone(tester);
    tester.view.padding = const FakeViewPadding(top: 24);
    final vault = await loaded(tester);
    await tester.pumpWidget(gate(vault));
    await tester.pumpAndSettle();
    await tester.tap(byKey('startHere'));
    await tester.pumpAndSettle();
    expect(byKey('back'), findsOneWidget);
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.dark);
  });

  testWidgets('a backup becomes the vault of a new device, and a wrong password or file makes none', (tester) async {
    phone(tester);
    final files = FolderFiles(dir);
    await tester.runAsync(() async {
      final other = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/other.json'));
      await other.load();
      await other.create(password);
      await other.put(const HostEntry(id: 'h1', name: 'Database', host: 'db.example.com', username: 'ops'));
      files.last = File('${dir.path}/backup.json')..writeAsStringSync(exportBackup(other));
    });
    final vault = await loaded(tester);
    await tester.pumpWidget(app(WelcomePage(vault: vault, commonPasswords: CommonPasswords({}), files: files)));
    await tester.tap(byKey('restoreBackup'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(byKey('restoreVault')).onPressed, isNull);

    Future<void> restoreWith(String typed) async {
      await tester.enterText(byKey('restorePassword'), typed);
      await tester.tap(byKey('restoreVault'));
      await tester.pump();
    }

    await tester.tap(byKey('chooseBackup'));
    await waitFor(tester, () => find.text('backup.json').evaluate().isNotEmpty, 'the chosen file');
    await restoreWith(testSecret());
    await waitFor(
      tester,
      () => find.text('That is not the master password of this backup.').evaluate().isNotEmpty,
      'the refusal',
    );
    expect(vault.status, VaultStatus.missing);
    expect(vaultFile().existsSync(), isFalse);

    await restoreWith(password);
    await waitFor(tester, () => vault.status == VaultStatus.unlocked, 'the vault');
    expect(vault.hosts.single.name, 'Database');
    final again = (await tester.runAsync(() async {
      final v = openVault();
      await v.load();
      return v.unlock(password);
    }))!;
    expect(again, isTrue, reason: 'it opens with the password of the backup');
  });

  testWidgets('an unlock that fails says so and can be tried again', (tester) async {
    phone(tester);
    (await loaded(tester, create: true)).dispose();
    final vault = BrokenVault(crypto: VaultCrypto.load(), resolveFile: () async => vaultFile());
    await tester.runAsync(vault.load);
    await tester.pumpWidget(gate(vault));
    await tester.enterText(byKey('unlockPassword'), password);
    await tester.tap(byKey('unlock'));
    await tester.pumpAndSettle();
    expect(find.textContaining('something went wrong on this device'), findsOneWidget);
    expect(tester.widget<FilledButton>(byKey('unlock')).onPressed, isNotNull);
  });

  testWidgets('after a wrong password the next try is typed at once, and can be seen', (tester) async {
    phone(tester);
    final vault = await loaded(tester, create: true);
    vault.lock();
    await tester.pumpWidget(gate(vault));
    final typed = testSecret();
    await tester.enterText(byKey('unlockPassword'), typed);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 1000 && find.text('Wrong master password.').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    EditableText field() =>
        tester.widget(find.descendant(of: byKey('unlockPassword'), matching: find.byType(EditableText)));
    expect(field().controller.text, isEmpty);
    expect(field().focusNode.hasFocus, isTrue);
    expect(field().obscureText, isTrue);
    await tester.tap(byKey('showPassword'));
    await tester.pumpAndSettle();
    expect(field().obscureText, isFalse);
  });

  testWidgets('a vault file that cannot be read shows what to do, and is kept aside when starting over', (
    tester,
  ) async {
    phone(tester);
    vaultFile().writeAsStringSync('not json');
    final vault = await loaded(tester);
    await tester.pumpWidget(gate(vault));
    expect(find.text('The vault file cannot be read'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(byKey('startOver'));
    await waitFor(tester, () => byKey('startHere').evaluate().isNotEmpty, 'the first screen');
    final kept = dir.listSync().whereType<File>().where((f) => f.path.contains('vault.json.damaged-'));
    expect(kept.single.readAsStringSync(), 'not json');
  });

  testWidgets('a vault from a newer version asks for an update and is left alone', (tester) async {
    phone(tester);
    const newer = '{"format": 99, "something": "else"}';
    vaultFile().writeAsStringSync(newer);
    final vault = await loaded(tester);
    await tester.pumpWidget(gate(vault));
    expect(find.text('Update Tildeck to open this vault'), findsOneWidget);
    expect(byKey('openReleases'), findsOneWidget);
    expect(byKey('startOver'), findsNothing);
    await tester.tap(byKey('tryAgain'));
    await waitFor(tester, () => tester.widget<OutlinedButton>(byKey('tryAgain')).onPressed != null, 'the check');
    expect(vaultFile().readAsStringSync(), newer);
  });

  testWidgets('a forgotten password of a vault without an account: erase it with a typed word, and start over', (
    tester,
  ) async {
    phone(tester);
    final vault = await loaded(
      tester,
      create: true,
      entries: [const HostEntry(id: 'h1', name: 'Database', host: 'db.example.com', username: 'ops')],
    );
    await tester.pumpWidget(gate(vault));
    expect(find.text('open: 1 hosts'), findsOneWidget);
    vault.lock();
    await tester.pumpAndSettle();

    await tester.tap(byKey('forgotPassword'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('openErase'));
    await tester.pumpAndSettle();
    expect(find.textContaining('deleted from this device for good'), findsOneWidget);
    VoidCallback? erase() => tester.widget<FilledButton>(byKey('eraseVault')).onPressed;
    expect(erase(), isNull);
    await tester.enterText(byKey('eraseWord'), 'era');
    await tester.pump();
    expect(erase(), isNull);
    await tester.enterText(byKey('eraseWord'), 'erase');
    await tester.pump();
    await tester.tap(byKey('eraseVault'));
    await waitFor(tester, () => byKey('startHere').evaluate().isNotEmpty, 'the first screen');
    await tester.pumpAndSettle();
    expect(byKey('eraseVault'), findsNothing);
    expect(find.text('open: 1 hosts', skipOffstage: false), findsNothing, reason: 'nothing of the old vault is left');
    expect(vaultFile().existsSync(), isFalse);
  });

  test('the password hint tells runs and repeats from words and random text', () {
    expect(passwordStrength('aaaaaaaaaaaaaaaa'), PasswordStrength.weak);
    expect(passwordStrength('abcdefghijklmnop'), PasswordStrength.weak);
    expect(passwordStrength('Password1234'), PasswordStrength.weak);
    expect(passwordStrength('lamp river tin cloud'), PasswordStrength.strong);
    expect(passwordStrength(testSecret()), PasswordStrength.strong);
  });
}
