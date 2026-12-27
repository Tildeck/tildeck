import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/activity.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/vault_gate.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

Future<void> touch(WidgetTester tester) async {
  await tester.tapAt(const Offset(10, 10));
  await tester.pump();
}

void main() {
  Future<PersonalVault> showOpenVault(WidgetTester tester, {DeviceSettingsStore? settings}) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-idle')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      return v;
    }))!;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: VaultGate(
          vault: vault,
          commonPasswords: CommonPasswords({}),
          settings: settings,
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    await touch(tester);
    return vault;
  }

  testWidgets('typing into a terminal keeps the vault open; idling locks it', (tester) async {
    final vault = await showOpenVault(tester);

    // Soft keyboard typing reaches a terminal without key events or touches.
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(minutes: 10));
      userActivity.ping();
    }
    await tester.pump();
    expect(vault.status, VaultStatus.unlocked, reason: '30 minutes of typing, never 15 idle');

    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(const Offset(20, 20));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(minutes: 10));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 40)));
    }
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('a page over the gate'))));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(minutes: 10));
      await tester.tapAt(const Offset(10, 10));
    }
    await tester.pump();
    expect(vault.status, VaultStatus.unlocked, reason: 'the wheel, and a touch on a page over the gate, are activity');

    await tester.pump(const Duration(minutes: 15, seconds: 1));
    expect(vault.status, VaultStatus.locked);
  });

  testWidgets('a change that arrives by itself is not activity', (tester) async {
    final vault = await showOpenVault(tester);
    await tester.pump(const Duration(minutes: 10));
    await tester.runAsync(() => vault.put(const SnippetEntry(id: 's', name: 'Disk', command: 'df')));
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    expect(vault.status, VaultStatus.locked);
  });

  testWidgets('with a lock time of eight hours the vault stays open that long', (tester) async {
    final vault = await showOpenVault(tester);
    await tester.runAsync(() => vault.put(const PreferencesEntry(autoLockMinutes: 480)));
    await touch(tester);
    await tester.pump(const Duration(hours: 7, minutes: 59));
    expect(vault.status, VaultStatus.unlocked);
    await tester.pump(const Duration(minutes: 2));
    expect(vault.status, VaultStatus.locked);
  });

  testWidgets('a computer set never to lock stays open for a day, also after a sleep', (tester) async {
    var now = DateTime.utc(2026, 7);
    await withClock(Clock(() => now), () async {
      final settings = DeviceSettingsStore(initial: const DeviceSettings(neverAutoLock: true));
      final vault = await showOpenVault(tester, settings: settings);
      await tester.pump(const Duration(hours: 24));
      now = now.add(const Duration(hours: 48));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await touch(tester);
      await tester.pump(const Duration(hours: 1));
      expect(vault.status, VaultStatus.unlocked);

      vault.lock();
      await tester.pumpAndSettle();
      expect(vault.status, VaultStatus.locked, reason: 'locking by hand still works');
    });
  });

  testWidgets('choosing never ends the running countdown, and going back to minutes starts a full one', (tester) async {
    final settings = DeviceSettingsStore();
    final vault = await showOpenVault(tester, settings: settings);
    await tester.pump(const Duration(minutes: 14));
    await settings.update(settings.value.copyWith(neverAutoLock: true));
    await tester.pump(const Duration(hours: 24));
    expect(vault.status, VaultStatus.unlocked);

    await touch(tester);
    await tester.pump(const Duration(minutes: 5));
    await settings.update(settings.value.copyWith(neverAutoLock: false));
    await tester.pump(const Duration(minutes: 14, seconds: 30));
    expect(vault.status, VaultStatus.unlocked);
    await tester.pump(const Duration(minutes: 1));
    expect(vault.status, VaultStatus.locked);
  });

  testWidgets('after a sleep longer than the lock time the vault locks at once', (tester) async {
    var slept = Duration.zero;
    await withClock(Clock(() => DateTime.utc(2026, 7).add(slept)), () async {
      final vault = await showOpenVault(tester);
      await tester.runAsync(() => vault.put(const PreferencesEntry(autoLockMinutes: 480)));
      await touch(tester);
      slept = const Duration(hours: 9);
      await tester.pump(const Duration(minutes: 1));
      expect(vault.status, VaultStatus.locked);
    });

    slept = Duration.zero;
    await withClock(Clock(() => DateTime.utc(2026, 7).add(slept)), () async {
      final vault = await showOpenVault(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      slept = const Duration(hours: 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(vault.status, VaultStatus.locked, reason: 'nothing is shown to whoever comes back');
    });

    slept = Duration.zero;
    await withClock(Clock(() => DateTime.utc(2026, 7).add(slept)), () async {
      final vault = await showOpenVault(tester);
      slept = const Duration(hours: 1);
      await touch(tester);
      expect(vault.status, VaultStatus.locked, reason: 'a touch after the time is over does not keep it open');
    });
  });
}
