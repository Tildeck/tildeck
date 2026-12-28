import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/platform/device_name.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/account_page.dart';
import 'package:tildeck/ui/connect_flow.dart';
import 'package:tildeck/ui/server_address_field.dart';
import 'package:tildeck/ui/sync_status.dart';
import 'package:tildeck/ui/vault_gate.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';

import 'account_support.dart';
import 'connect_support.dart';

void main() {
  useFakeServerForEachTest();
  late AppLocalizations t;

  Finder byKey(String key) => find.byKey(ValueKey(key));
  bool shown(String key) => byKey(key).evaluate().isNotEmpty;

  Widget app(Widget home, {Locale locale = const Locale('en')}) => MaterialApp(
    theme: buildTheme(Brightness.light),
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: home,
  );

  SyncServices servicesOf(Device device) => SyncServices(
    vault: device.vault,
    engine: device.engine,
    accounts: device.accounts,
    checker: ServerChecker(client: server.client),
    commonPasswords: CommonPasswords({}),
  );

  Future<void> until(
    WidgetTester tester,
    bool Function() done,
    String what, {
    Duration step = const Duration(milliseconds: 20),
  }) async {
    for (var i = 0; i < 1000; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(step);
      if (done()) return;
    }
    fail('timed out waiting for $what');
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(byKey(key));
    await tester.pump();
    await tester.tap(byKey(key));
    await tester.pump();
  }

  void testDevice(String description, WidgetTesterCallback body) => testWidgets(description, (tester) async {
    await body(tester);
    await tester.pumpWidget(const SizedBox());
    for (final device in devices) {
      device.engine.dispose();
      await tester.runAsync(device.vault.flush);
    }
    devices.clear();
  });

  Future<Device> newDevice(WidgetTester tester) async {
    t = await AppLocalizations.delegate.load(const Locale('en'));
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final device = (await tester.runAsync(() => Device('new').load()))!;
    await tester.pumpWidget(
      app(
        VaultGate(
          vault: device.vault,
          commonPasswords: CommonPasswords({}),
          sync: servicesOf(device),
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(byKey('connectServer'));
    await tester.pumpAndSettle();
    return device;
  }

  Future<void> fill(WidgetTester tester, {String? invite}) async {
    await tester.enterText(byKey('syncEmail'), email);
    if (invite != null) await tester.enterText(byKey('syncInvite'), invite);
    await tester.enterText(byKey('syncPassword'), password);
    await tester.enterText(byKey('syncPasswordAgain'), password);
  }

  Future<String> saveKey(WidgetTester tester) async {
    await tap(tester, 'createContinue');
    await until(tester, () => shown('recoveryKey'), 'the recovery key');
    await tap(tester, 'recoverySaved');
    return tester.widget<SelectableText>(byKey('recoveryKey')).data!;
  }

  testDevice('a new device creates an account, and its first steps say that it is synced', (tester) async {
    final device = await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    expect(shown('syncInvite'), isFalse, reason: 'open registration asks for no code');
    await fill(tester);
    await saveKey(tester);
    expect(server.account == null, isTrue, reason: 'nothing is created before the key is saved');
    expect(device.vault.status, VaultStatus.missing);

    await tap(tester, 'recoveryContinue');
    await until(tester, () => shown('firstStepsDone') && !shown('recoveryKey'), 'the first steps');
    expect(shown('firstImport') && shown('firstHost'), isTrue);
    await until(tester, () => find.text(t.syncedWith('sync.example.test')).evaluate().isNotEmpty, 'the first sync');
    await tester.pumpAndSettle();
    await tester.tap(byKey('firstStepsDone'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });

  testDevice('a closed server says so before anything is typed', (tester) async {
    server.registration = 'closed';
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    expect(find.text(t.errorRegistrationClosed), findsOneWidget);
    expect(shown('syncEmail'), isFalse, reason: 'creating an account is not offered');
    await tester.tap(byKey('chooseSignIn'));
    await tester.pumpAndSettle();
    expect(shown('syncSignIn'), isTrue);
  });

  testDevice('a server by invitation needs the code; an older server leaves it optional', (tester) async {
    server.registration = 'invite';
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester);
    await tap(tester, 'createContinue');
    expect(find.text(t.fieldRequired), findsOneWidget);

    server.registration = null;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await chooseOnServer(tester, 'chooseCreate');
    expect(find.text(t.inviteCodeHelp), findsOneWidget);
    await fill(tester, invite: '');
    await saveKey(tester);
  });

  testDevice('a refusal returns to the details, and the same recovery key stays', (tester) async {
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester);
    final key = await saveKey(tester);
    server.registration = 'closed';
    await tap(tester, 'recoveryContinue');
    await until(tester, () => shown('syncError'), 'the refusal');
    expect(find.text(t.errorRegistrationClosed), findsOneWidget);
    expect(tester.widget<TextFormField>(byKey('syncEmail')).controller!.text, email);

    server
      ..registration = 'open'
      ..losesAnswersOf.add('/api/account/register');
    expect(await saveKey(tester) == key, isTrue);
    await tap(tester, 'recoveryContinue');
    await until(tester, () => find.text(t.errorMaybeRegistered).evaluate().isNotEmpty, 'what to do next');
  });

  testDevice('an invitation that a lost answer used up leads to the recovery key, not to a dead end', (tester) async {
    server
      ..registration = 'invite'
      ..losesAnswersOf.add('/api/account/register');
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester, invite: 'code');
    await saveKey(tester);
    await tap(tester, 'recoveryContinue');
    await until(tester, () => find.text(t.errorMaybeRegistered).evaluate().isNotEmpty, 'the lost answer');

    server.losesAnswersOf.clear();
    await tap(tester, 'recoveryContinue');
    await until(tester, () => find.text(t.errorProbablyRegistered).evaluate().isNotEmpty, 'the way in');
    expect(shown('recoveryKey'), isTrue);
  });

  testDevice('what was typed for one server never reaches another, and a password stays with its form', (tester) async {
    server.registration = 'invite';
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester, invite: 'code');
    final key = await saveKey(tester);
    String typed(String field) => tester.widget<TextFormField>(byKey(field)).controller!.text;
    Future<void> back(int steps) async {
      for (var i = 0; i < steps; i++) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
    }

    await back(2);
    await tester.tap(byKey('chooseSignIn'));
    await tester.pumpAndSettle();
    expect(typed('syncPassword'), isEmpty);

    await back(2);
    await chooseOnServer(tester, 'chooseCreate', address: 'https://other.example.test');
    expect([typed('syncInvite'), typed('syncPassword'), typed('syncPasswordAgain')], everyElement(isEmpty));
    await fill(tester, invite: 'other');
    expect(await saveKey(tester) == key, isFalse);
  });

  testDevice('locking the vault takes the recovery key and the typed password off the settings page', (tester) async {
    t = await AppLocalizations.delegate.load(const Locale('en'));
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final device = (await tester.runAsync(() async {
      final device = await Device('mine').load();
      await device.vault.create(password);
      return device;
    }))!;
    await tester.pumpWidget(app(AccountPage(services: servicesOf(device))));
    await chooseOnServer(tester, 'chooseCreate');
    await tester.enterText(byKey('syncEmail'), email);
    await tester.enterText(byKey('syncPassword'), password);
    await saveKey(tester);

    device.vault.lock();
    await tester.pump();
    expect(shown('recoveryKey'), isFalse);
    await tester.runAsync(() => device.vault.unlock(password));
    await tester.pumpAndSettle();
    expect(shown('syncAddress') && !shown('recoveryKey'), isTrue);
  });

  testDevice('a refused device stops waiting and can ask again', (tester) async {
    await tester.runAsync(registered);
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseSignIn');
    await tester.enterText(byKey('syncEmail'), email);
    await tester.enterText(byKey('syncPassword'), password);
    await tap(tester, 'syncSignIn');
    await until(tester, () => find.text(t.pendingWaiting).evaluate().isNotEmpty, 'the wait');
    server.devices.values.singleWhere((d) => d['status'] == 'pending')
      ..['status'] = 'revoked'
      ..['claim'] = null;
    await tester.pump(const Duration(seconds: 5));
    await until(tester, () => find.text(t.errorDeviceRevoked).evaluate().isNotEmpty, 'the refusal');
    expect(find.text(t.pendingWaiting), findsNothing);
    await tap(tester, 'pendingLeave');
    await tester.pumpAndSettle();
    expect(shown('syncSignIn'), isTrue);
  });

  testDevice('an answer that comes after the wait was cancelled changes nothing', (tester) async {
    await tester.runAsync(registered);
    final device = await newDevice(tester);
    await chooseOnServer(tester, 'chooseSignIn');
    await tester.enterText(byKey('syncEmail'), email);
    await tester.enterText(byKey('syncPassword'), password);
    await tap(tester, 'syncSignIn');
    await until(tester, () => shown('pendingLeave'), 'the wait');
    server.devices.values.singleWhere((d) => d['status'] == 'pending')['claim'] = null;
    final answer = Completer<void>();
    server.duringAnswer = () => answer.future;
    await tester.pump(const Duration(seconds: 5));
    await tap(tester, 'pendingLeave');
    await tester.pumpAndSettle();
    expect(shown('syncSignIn'), isTrue);

    answer.complete();
    server.duringAnswer = null;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(shown('syncSignIn') && !shown('syncError'), isTrue);
    expect(device.vault.status, VaultStatus.missing);
  });

  testDevice('a server that stops answering does not hold the user on the page', (tester) async {
    final device = await newDevice(tester);
    await chooseOnServer(tester, 'chooseSignIn');
    await tester.enterText(byKey('syncEmail'), email);
    await tester.enterText(byKey('syncPassword'), password);
    final answer = Completer<void>();
    server.duringAnswer = () => answer.future;
    await tap(tester, 'syncSignIn');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(shown('connectServer'), isTrue);
    answer.complete();
    server.duringAnswer = null;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(device.vault.status, VaultStatus.missing);
  });

  testDevice('an approved device finishes signing in once, with nothing left to cancel', (tester) async {
    await tester.runAsync(registered);
    t = await AppLocalizations.delegate.load(const Locale('en'));
    final device = (await tester.runAsync(() => Device('new').load()))!;
    final prepared = Completer<void>();
    var finished = 0;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: SingleChildScrollView(
            child: ConnectFlow(
              services: servicesOf(device),
              onConnected: ({required newAccount}) {
                finished++;
                return prepared.future;
              },
            ),
          ),
        ),
      ),
    );
    await chooseOnServer(tester, 'chooseSignIn');
    await tester.enterText(byKey('syncEmail'), email);
    await tester.enterText(byKey('syncPassword'), password);
    await tap(tester, 'syncSignIn');
    await until(tester, () => shown('pendingLeave'), 'the wait');
    server.devices.values.singleWhere((d) => d['status'] == 'pending')['status'] = 'active';
    await tester.pump(const Duration(seconds: 5));
    await until(tester, () => finished > 0, 'the approval');
    await until(tester, () => syncStateOf(device.vault, device.engine) == SyncState.synced, 'the vault');
    expect(shown('pendingLeave'), isFalse);
    expect(tester.widget<FilledButton>(byKey('syncSignIn')).onPressed, isNull);
    prepared.complete();
    await tester.pumpAndSettle();
    expect(finished, 1);
  });

  testDevice('an account that is created while the page closes leaves the page below open', (tester) async {
    final device = await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester);
    await saveKey(tester);
    final answer = Completer<void>();
    server.duringAnswer = () => answer.future;
    await tap(tester, 'recoveryContinue');
    await until(tester, () => server.account != null, 'the request');
    server.duringAnswer = null;
    await tester.binding.handlePopRoute();
    await tester.pump();
    answer.complete();
    await until(tester, () => device.vault.account != null, 'the account', step: const Duration(milliseconds: 1));
    expect(shown('recoveryKey'), isTrue, reason: 'the page is still closing');
    await until(tester, () => syncStateOf(device.vault, device.engine) == SyncState.synced, 'the first sync');
    await tester.pumpAndSettle();
    expect(shown('firstStepsDone') && !shown('recoveryKey'), isTrue);
  });

  testDevice('another email after an uncertain registration gets a recovery key of its own', (tester) async {
    server.losesAnswersOf.add('/api/account/register');
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester);
    final key = await saveKey(tester);
    await tap(tester, 'recoveryContinue');
    await until(tester, () => find.text(t.errorMaybeRegistered).evaluate().isNotEmpty, 'the lost answer');

    Future<String> keyFor(String typed) async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.enterText(byKey('syncEmail'), typed);
      return saveKey(tester);
    }

    expect(await keyFor(email.toUpperCase()) == key, isTrue);
    expect(await keyFor('other@example.test') == key, isFalse);
  });

  testDevice('the account is not offered again while its first steps are prepared', (tester) async {
    t = await AppLocalizations.delegate.load(const Locale('en'));
    final device = (await tester.runAsync(() => Device('new').load()))!;
    final prepared = Completer<void>();
    await tester.pumpWidget(
      app(
        Scaffold(
          body: SingleChildScrollView(
            child: ConnectFlow(services: servicesOf(device), onConnected: ({required newAccount}) => prepared.future),
          ),
        ),
      ),
    );
    await chooseOnServer(tester, 'chooseCreate');
    await fill(tester);
    await saveKey(tester);
    await tap(tester, 'recoveryContinue');
    await until(tester, () => syncStateOf(device.vault, device.engine) == SyncState.synced, 'the first sync');
    expect(tester.widget<FilledButton>(byKey('recoveryContinue')).onPressed, isNull);
    prepared.complete();
    await until(tester, () => tester.widget<FilledButton>(byKey('recoveryContinue')).onPressed != null, 'the end');
  });

  testDevice('the system back goes one step back, and leaves from the first step', (tester) async {
    await newDevice(tester);
    await chooseOnServer(tester, 'chooseSignIn');
    for (final key in ['chooseSignIn', 'syncAddress', 'startHere']) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(shown(key), isTrue, reason: key);
    }
  });

  testDevice('the address keeps https:// in view on the left, and drops a pasted one', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      for (final localHttp in [false, true]) {
        final controller = TextEditingController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          app(
            Scaffold(
              body: ServerAddressField(
                key: UniqueKey(),
                fieldKey: const ValueKey('address'),
                controller: controller,
                allowsLocalHttp: localHttp,
                enabled: true,
              ),
            ),
            locale: locale,
          ),
        );
        await tester.enterText(byKey('address'), 'https://sync.example.com');
        await tester.pump();
        expect(controller.text, 'sync.example.com');
        final scheme = tester.getRect(find.text('https://')), typed = tester.getRect(find.byType(EditableText));
        expect(scheme.right, lessThanOrEqualTo(typed.left + 1), reason: '$locale');

        await tester.enterText(byKey('address'), 'http://localhost:8280');
        await tester.pump();
        expect(controller.text, localHttp ? 'http://localhost:8280' : 'localhost:8280');
        expect(find.text('https://'), localHttp ? findsNothing : findsOneWidget);
      }
    }
  });

  testDevice('the sync button follows the state of the sync', (tester) async {
    t = await AppLocalizations.delegate.load(const Locale('en'));
    final device = (await tester.runAsync(() async => (await registered()).$1))!;
    final vault = device.vault, engine = device.engine;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: SyncStatusButton(services: servicesOf(device), onPressed: () {}),
        ),
      ),
    );
    String said() => tester.widget<IconButton>(byKey('openSync')).tooltip!;
    expect((syncStateOf(vault, engine), said()), (SyncState.synced, t.syncedWith('sync.example.test')));

    await tester.runAsync(
      () => vault.put(HostEntry(id: vault.newId(), name: 'web', host: 'web.example.com', username: 'ops')),
    );
    await tester.pump();
    expect((syncStateOf(vault, engine), said()), (SyncState.waiting, t.syncStateWaiting));

    server.offline = true;
    await tester.runAsync(engine.sync);
    await tester.pump();
    expect((engine.problem, said()), (SyncProblem.unreachable, t.problemUnreachable));

    server.offline = false;
    server.duringAnswer = () async => expect(syncStateOf(vault, engine), SyncState.problem);
    await tester.runAsync(engine.sync);
    server.duringAnswer = null;
    await tester.pump();
    expect(syncStateOf(vault, engine), SyncState.synced);

    await tester.runAsync(() => vault.setAccount(null));
    await tester.pump();
    expect((syncStateOf(vault, engine), said()), (SyncState.notConnected, t.syncStateNotConnected));
  });

  test('the device name is what the system calls it, never empty and not too long for the server', () {
    expect(readableDeviceName(' Pixel 9 ', otherwise: 'Android'), 'Pixel 9');
    for (final nothing in [null, '  ', 'localhost']) {
      expect(readableDeviceName(nothing, otherwise: 'Android'), 'Android');
    }
    final long = readableDeviceName('📱' * 150, otherwise: 'Android');
    expect(long.runes.length, longestDeviceName);
  });
}
