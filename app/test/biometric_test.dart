import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/biometric_settings.dart';
import 'package:tildeck/ui/vault_gate.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/platform/biometric.dart';
import 'package:tildeck/vault/biometric_unlock.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

final password = testSecret();
const text = BiometricPromptText(title: 'Unlock', subtitle: 'Tildeck', cancel: 'Use the master password');

class FakeBiometrics implements BiometricPlatform {
  FakeBiometrics({required this.keepsKey, this.newKeysTakeScreenLock = false});

  @override
  final bool keepsKey;
  bool enrolled = true;
  bool newKeysTakeScreenLock;
  ProtectedKey? released;

  /// What the user does at the next prompt.
  BiometricFailure? next;
  final _secrets = <String, Uint8List>{};

  /// A system key, new for each registration: another system, or another
  /// registration on this one, has another key.
  static Uint8List _newKey() => Uint8List.fromList(testBytes(32));

  /// Prompts shown, and whether the app is in front: like Android, a prompt
  /// opened in the background is closed by the system at once.
  int prompts = 0;
  bool Function() inFront = () => true;

  Uint8List _xor(Uint8List data, Uint8List key) =>
      Uint8List.fromList([for (var i = 0; i < data.length; i++) data[i] ^ key[i % key.length]]).asUnmodifiableView();

  void _check() {
    prompts++;
    if (!inFront()) throw const BiometricException(BiometricFailure.interrupted);
    final failure = next;
    next = null;
    if (failure != null) throw BiometricException(failure);
  }

  @override
  Future<UnlockSupport> supportForNewKey() async => newKeysTakeScreenLock
      ? UnlockSupport.screenLock
      : enrolled
      ? UnlockSupport.biometric
      : UnlockSupport.none;

  @override
  Future<bool> canUseKey({required bool screenLock}) async => screenLock || enrolled;

  @override
  Future<ProtectedKey> protect(String vaultId, Uint8List key, BiometricPromptText text) async {
    _check();
    final secret = _secrets[vaultId] = _newKey();
    return (nonce: Uint8List(12), ciphertext: _xor(key, secret), screenLock: newKeysTakeScreenLock);
  }

  @override
  Future<Uint8List> release(String vaultId, ProtectedKey protected, BiometricPromptText text) async {
    released = protected;
    _check();
    final secret = _secrets[vaultId];
    if (secret == null) throw const BiometricException(BiometricFailure.invalidated);
    return _xor(protected.ciphertext, secret);
  }

  @override
  Future<Uint8List> enrollSigner(String vaultId, Uint8List challenge) async {
    _check();
    _secrets[vaultId] = _newKey();
    return sign(vaultId, challenge);
  }

  @override
  Future<Uint8List> sign(String vaultId, Uint8List challenge) async {
    _check();
    final secret = _secrets[vaultId];
    if (secret == null) throw const BiometricException(BiometricFailure.invalidated);
    return _xor(challenge, secret);
  }

  @override
  Future<void> remove(String vaultId) async => _secrets.remove(vaultId);

  /// A new fingerprint, or a deleted Hello key.
  void invalidate() => _secrets.clear();
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-bio'));
  tearDown(() => dir.delete(recursive: true));

  File file() => File('${dir.path}/vault.json');
  Future<PersonalVault> open() async {
    final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => file());
    await v.load();
    return v;
  }

  for (final keepsKey in [true, false]) {
    final system = keepsKey ? 'Android' : 'Windows';

    test('$system: turned on with the master password, it unlocks the vault, and survives a restart', () async {
      final vault = await open();
      await vault.create(password);
      await vault.put(const HostEntry(id: 'h1', name: 'Database', host: 'db.example.com', username: 'ops'));
      final platform = FakeBiometrics(keepsKey: keepsKey);
      final bio = BiometricUnlock(vault, platform);
      expect(await bio.enable('not-the-password-123', text), isFalse);
      expect(vault.biometricEnabled, isFalse);
      expect(await bio.enable(password, text), isTrue);
      expect(vault.biometricEnabled, isTrue);

      // Nothing on disk opens the vault without the system's key.
      final saved = jsonDecode(await file().readAsString()) as Map<String, dynamic>;
      expect(saved['biometric'], isNotNull);
      expect((saved['biometric'] as Map).containsKey('protected_key'), keepsKey);

      vault.lock();
      final again = await open();
      final bioAgain = BiometricUnlock(again, platform);
      expect(await bioAgain.offered(), isTrue);
      expect(await bioAgain.unlock(text), isTrue);
      expect(again.status, VaultStatus.unlocked);
      expect(again.hosts.single.name, 'Database');
    });

    test('$system: a cancel keeps the vault locked; a lost system key turns it off', () async {
      final vault = await open();
      await vault.create(password);
      final platform = FakeBiometrics(keepsKey: keepsKey);
      final bio = BiometricUnlock(vault, platform);
      await bio.enable(password, text);
      vault.lock();

      platform.next = BiometricFailure.cancelled;
      expect(await bio.unlock(text), isFalse);
      expect(vault.status, VaultStatus.locked);
      expect(vault.biometricEnabled, isTrue, reason: 'a cancel changes nothing');

      platform.invalidate();
      await expectLater(bio.unlock(text), throwsA(isA<BiometricException>()));
      expect(vault.biometricEnabled, isFalse);
      expect(await vault.unlock(password), isTrue, reason: 'the master password always works');
    });
  }

  test('a key that does not open wrap_bio is refused, and the master password still works', () async {
    final vault = await open();
    await vault.create(password);
    await BiometricUnlock(vault, FakeBiometrics(keepsKey: false)).enable(password, text);
    vault.lock();
    final other = FakeBiometrics(keepsKey: false);
    await other.enrollSigner(vault.vaultId, Uint8List(0));
    await expectLater(BiometricUnlock(vault, other).unlock(text), throwsA(isA<BiometricException>()));
    expect(vault.status, VaultStatus.locked);
    expect(await vault.unlock(password), isTrue);
  });

  test('a new master password or the recovery key removes it; turning it off deletes the system key', () async {
    final vault = await open();
    await vault.create(password);
    final platform = FakeBiometrics(keepsKey: true);
    final bio = BiometricUnlock(vault, platform);
    await bio.enable(password, text);
    await vault.replaceWrap(kdf: vault.kdf, wrapPw: vault.wrapPw);
    expect(vault.biometricEnabled, isFalse);

    await bio.enable(password, text);
    await bio.disable();
    expect(vault.biometricEnabled, isFalse);
    await expectLater(
      platform.release(vault.vaultId, (nonce: Uint8List(12), ciphertext: Uint8List(32), screenLock: false), text),
      throwsA(isA<BiometricException>()),
    );
  });

  test('the vault file remembers that a key takes the screen lock, and a file without it is biometrics only', () async {
    final vault = await open();
    await vault.create(password);
    final platform = FakeBiometrics(keepsKey: true, newKeysTakeScreenLock: true)..enrolled = false;
    await BiometricUnlock(vault, platform).enable(password, text);
    expect(vault.biometricTakesScreenLock, isTrue);

    final again = await open();
    final bioAgain = BiometricUnlock(again, platform);
    expect(await bioAgain.offered(), isTrue);
    expect(await bioAgain.unlock(text), isTrue);
    expect(platform.released!.screenLock, isTrue);

    final stored = jsonDecode(await file().readAsString()) as Map<String, dynamic>;
    (stored['biometric'] as Map).remove('screen_lock');
    await file().writeAsString(jsonEncode(stored));
    final old = await open();
    expect(old.biometricTakesScreenLock, isFalse);
    platform.enrolled = true;
    expect(await BiometricUnlock(old, platform).unlock(text), isTrue);
    expect(platform.released!.screenLock, isFalse);
  });

  test('a change that is not written leaves the kind of key as it was', () async {
    final vault = await open();
    await vault.create(password);
    final bio = BiometricUnlock(vault, FakeBiometrics(keepsKey: true, newKeysTakeScreenLock: true));
    await bio.enable(password, text);
    final blocked = Directory('${file().path}.$pid.tmp')..createSync();
    await expectLater(bio.disable(), throwsA(isA<FileSystemException>()));
    blocked.deleteSync();
    expect((vault.biometricEnabled, vault.biometricTakesScreenLock), (true, true));
    await bio.disable();
    expect((vault.biometricEnabled, vault.biometricTakesScreenLock), (false, false));
  });

  test('a vault that locks while the system asks is left without a key', () async {
    final vault = await open();
    await vault.create(password);
    final platform = FakeBiometrics(keepsKey: true, newKeysTakeScreenLock: true);
    platform.inFront = () {
      vault.lock();
      return true;
    };
    await expectLater(BiometricUnlock(vault, platform).enable(password, text), throwsA(isA<StateError>()));
    expect((vault.status, vault.biometricEnabled), (VaultStatus.locked, false));
    expect(await file().readAsString(), isNot(contains('wrap_bio')));
  });

  test('the platform channel says which key it asks about, and what a new one would accept', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('tildeck/biometric');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const platform = ChannelBiometricPlatform();
    for (final (answer, support) in [
      ('available', UnlockSupport.biometric),
      ('screen_lock', UnlockSupport.screenLock),
      ('none', UnlockSupport.none),
    ]) {
      messenger.setMockMethodCallHandler(channel, (call) async => answer);
      expect(await platform.supportForNewKey(), support);
    }

    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'support' => (call.arguments as Map)['screenLock'] == true ? 'screen_lock' : 'none',
        'enroll' => {'nonce': Uint8List(12), 'ciphertext': Uint8List(48), 'screenLock': true},
        _ => Uint8List.fromList([if ((call.arguments as Map)['screenLock'] == true) 1 else 0]),
      },
    );
    expect(await platform.canUseKey(screenLock: true), isTrue);
    expect(await platform.canUseKey(screenLock: false), isFalse);
    final protected = await platform.protect('v', Uint8List(32), text);
    expect(protected.screenLock, isTrue);
    expect(await platform.release('v', protected, text), [1]);
  });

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

  Future<void> waitFor(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 2000; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
      if (done()) return;
    }
    fail('timed out waiting for $what');
  }

  testWidgets('the unlock screen asks for the biometric at once, and offers it again after a cancel', (tester) async {
    final platform = FakeBiometrics(keepsKey: true);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      await BiometricUnlock(v, platform).enable(password, text);
      v.lock();
      return v;
    }))!;
    platform.next = BiometricFailure.cancelled;
    await tester.pumpWidget(
      app(
        VaultGate(
          vault: vault,
          commonPasswords: CommonPasswords({}),
          biometrics: BiometricUnlock(vault, platform),
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    await waitFor(tester, () => find.byKey(const ValueKey('unlockBiometric')).evaluate().isNotEmpty, 'the button');
    expect(vault.status, VaultStatus.locked, reason: 'the first prompt was cancelled');
    await tester.tap(find.byKey(const ValueKey('unlockBiometric')));
    await waitFor(tester, () => vault.status == VaultStatus.unlocked, 'the unlock');
  });

  testWidgets('locked as the app leaves, it asks for the biometric when the app is back, not before', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    final platform = FakeBiometrics(keepsKey: true)
      ..inFront = () => const [null, AppLifecycleState.resumed].contains(WidgetsBinding.instance.lifecycleState);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      await BiometricUnlock(v, platform).enable(password, text);
      return v;
    }))!;
    final settings = DeviceSettingsStore(initial: const DeviceSettings(backgroundLock: BackgroundLock.immediately));
    await tester.pumpWidget(
      app(
        VaultGate(
          vault: vault,
          commonPasswords: CommonPasswords({}),
          biometrics: BiometricUnlock(vault, platform),
          settings: settings,
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(vault.status, VaultStatus.unlocked);
    platform.prompts = 0;

    // The app leaves: the vault locks and the unlock screen is built in the background.
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await waitFor(tester, () => vault.status == VaultStatus.locked, 'the lock');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(platform.prompts, 0, reason: 'no prompt the system would close unseen');

    // On the way back the first frame comes while the app is inactive, not
    // yet in front: that is when the unlock screen is built. A prompt opened
    // then is closed by the system.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await waitFor(
      tester,
      () => find.byKey(const ValueKey('unlockBiometric')).evaluate().isNotEmpty,
      'the unlock screen',
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(platform.prompts, 0, reason: 'not yet in front');

    // In front: the prompt comes, and unlocks.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waitFor(tester, () => vault.status == VaultStatus.unlocked, 'the unlock');
    expect(platform.prompts, 1);
  });

  testWidgets('a prompt the system closes is asked again when the app is back, without an error', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    final platform = FakeBiometrics(keepsKey: true);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      await BiometricUnlock(v, platform).enable(password, text);
      v.lock();
      return v;
    }))!;
    platform
      ..prompts = 0
      ..next = BiometricFailure.interrupted;
    await tester.pumpWidget(
      app(
        VaultGate(
          vault: vault,
          commonPasswords: CommonPasswords({}),
          biometrics: BiometricUnlock(vault, platform),
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    await waitFor(tester, () => platform.prompts == 1, 'the first prompt');
    await tester.pumpAndSettle();
    expect(vault.status, VaultStatus.locked);
    expect(find.byKey(const ValueKey('biometricProblem')), findsNothing, reason: 'not the user cancelling');
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await waitFor(tester, () => vault.status == VaultStatus.unlocked, 'the unlock');
    expect(platform.prompts, 2);
  });

  testWidgets('biometric unlock is turned on in the settings with the master password, and off', (tester) async {
    final platform = FakeBiometrics(keepsKey: false);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      return v;
    }))!;
    await tester.pumpWidget(app(Scaffold(body: BiometricSettings(biometrics: BiometricUnlock(vault, platform)))));
    await waitFor(tester, () => find.byKey(const ValueKey('biometricSwitch')).evaluate().isNotEmpty, 'the switch');

    await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('biometricPassword')), 'not-the-password-123');
    await tester.tap(find.byKey(const ValueKey('biometricConfirm')));
    await waitFor(tester, () => find.byKey(const ValueKey('biometricError')).evaluate().isNotEmpty, 'the refusal');
    expect(vault.biometricEnabled, isFalse);

    await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('biometricPassword')), password);
    await tester.tap(find.byKey(const ValueKey('biometricConfirm')));
    SwitchListTile switchTile() => tester.widget<SwitchListTile>(find.byKey(const ValueKey('biometricSwitch')));
    await waitFor(tester, () => vault.biometricEnabled && switchTile().onChanged != null, 'on');
    expect(switchTile().value, isTrue);

    await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
    await waitFor(tester, () => !vault.biometricEnabled, 'off');
  });

  testWidgets('a change that cannot be written is not shown as made, and says so', (tester) async {
    final platform = FakeBiometrics(keepsKey: false);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      return v;
    }))!;
    await tester.pumpWidget(app(Scaffold(body: BiometricSettings(biometrics: BiometricUnlock(vault, platform)))));
    await waitFor(tester, () => find.byKey(const ValueKey('biometricSwitch')).evaluate().isNotEmpty, 'the switch');
    SwitchListTile switchTile() => tester.widget<SwitchListTile>(find.byKey(const ValueKey('biometricSwitch')));
    bool failed() => find.byKey(const ValueKey('biometricError')).evaluate().isNotEmpty;
    bool idle() => switchTile().onChanged != null;
    Future<void> turnOn() async {
      await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('biometricPassword')), password);
      await tester.tap(find.byKey(const ValueKey('biometricConfirm')));
    }

    final blocked = Directory('${file().path}.$pid.tmp')..createSync();
    await turnOn();
    await waitFor(tester, () => failed() && idle(), 'the failure');
    expect(switchTile().value, isFalse);

    blocked.deleteSync();
    await turnOn();
    await waitFor(tester, () => vault.biometricEnabled && idle(), 'on');
    expect(failed(), isFalse);

    blocked.createSync();
    await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
    await waitFor(tester, () => failed() && idle(), 'the second failure');
    expect(switchTile().value, isTrue);
    blocked.deleteSync();
  });

  testWidgets('a phone with only a code can open the vault with it, and says when the lock of the screen changed', (
    tester,
  ) async {
    final platform = FakeBiometrics(keepsKey: true, newKeysTakeScreenLock: true)..enrolled = false;
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      return v;
    }))!;
    final biometrics = BiometricUnlock(vault, platform);
    await tester.pumpWidget(app(Scaffold(body: BiometricSettings(biometrics: biometrics))));
    await waitFor(tester, () => find.byKey(const ValueKey('biometricSwitch')).evaluate().isNotEmpty, 'the switch');
    expect(find.text('Unlock with biometrics or screen lock'), findsOneWidget);
    expect(find.textContaining("Anyone who knows the phone's code can open it."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
    await tester.pumpAndSettle();
    expect(find.text('Turn on unlocking with biometrics or screen lock'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('biometricPassword')), password);
    await tester.tap(find.byKey(const ValueKey('biometricConfirm')));
    await waitFor(tester, () => vault.biometricEnabled, 'on');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('biometricOnlyHint')), findsNothing);

    platform.next = BiometricFailure.cancelled;
    vault.lock();
    await tester.pumpWidget(app(UnlockPage(vault: vault, biometrics: biometrics)));
    final button = find.widgetWithText(OutlinedButton, 'Unlock with biometrics or screen lock');
    await waitFor(tester, () => button.evaluate().isNotEmpty, 'the button');
    platform.invalidate();
    await tester.pumpAndSettle();
    await tester.tap(button);
    final reason = find.textContaining('the screen lock or the biometrics of this phone changed');
    await waitFor(tester, () => reason.evaluate().isNotEmpty, 'the reason');
    expect(button, findsNothing);
    expect(vault.biometricEnabled, isFalse);
  });

  testWidgets('where it was turned on for biometrics only, the settings say how to use the code of the phone', (
    tester,
  ) async {
    final platform = FakeBiometrics(keepsKey: true);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      await BiometricUnlock(v, platform).enable(password, text);
      return v;
    }))!;
    final hint = find.byKey(const ValueKey('biometricOnlyHint'));
    Future<void> showSettings() async {
      await tester.pumpWidget(
        app(
          Scaffold(
            body: BiometricSettings(key: UniqueKey(), biometrics: BiometricUnlock(vault, platform)),
          ),
        ),
      );
      await waitFor(tester, () => find.byKey(const ValueKey('biometricSwitch')).evaluate().isNotEmpty, 'the switch');
    }

    await showSettings();
    expect(hint, findsNothing, reason: 'this phone has nothing more to offer');
    platform.newKeysTakeScreenLock = true;
    await showSettings();
    expect(hint, findsOneWidget);
    expect(find.text('Unlock with biometrics'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('biometricSwitch')));
    await waitFor(tester, () => !vault.biometricEnabled, 'off');
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    expect(find.text('Unlock with biometrics or screen lock'), findsOneWidget);
  });

  testWidgets('a key for biometrics only is not asked for when they are off, though the phone has a code', (
    tester,
  ) async {
    final platform = FakeBiometrics(keepsKey: true);
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      await BiometricUnlock(v, platform).enable(password, text);
      v.lock();
      return v;
    }))!;
    platform
      ..prompts = 0
      ..enrolled = false
      ..newKeysTakeScreenLock = true;
    await tester.pumpWidget(app(UnlockPage(vault: vault, biometrics: BiometricUnlock(vault, platform))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(platform.prompts, 0);
    expect(find.byKey(const ValueKey('unlockBiometric')), findsNothing);
    expect(find.byKey(const ValueKey('biometricProblem')), findsNothing);
  });

  testWidgets('without biometrics on the device, the setting is not shown', (tester) async {
    final platform = FakeBiometrics(keepsKey: true)..enrolled = false;
    final vault = (await tester.runAsync(() async {
      final v = await open();
      await v.create(password);
      return v;
    }))!;
    await tester.pumpWidget(app(Scaffold(body: BiometricSettings(biometrics: BiometricUnlock(vault, platform)))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('biometricSwitch')), findsNothing);
  });
}
