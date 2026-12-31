import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/folder_view.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/platform/background_connections.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/settings/shortcuts.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/terminal/key_bar_layout.dart';
import 'package:tildeck/terminal/keyword_highlighter.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/account_page.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/ui/vault_gate.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_sync_server.dart';
import 'hosts_support.dart' show newVault;
import 'test_secrets.dart';
import 'waits.dart';

final password = testSecret();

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

SyncServices services(PersonalVault vault) {
  final server = FakeSyncServer();
  final engine = SyncEngine(
    vault: vault,
    serverFor: (address) => SyncServer(address, client: server.client),
    changeDelay: const Duration(days: 1),
    interval: const Duration(days: 1),
  );
  return SyncServices(
    vault: vault,
    engine: engine,
    accounts: AccountService(vault: vault, engine: engine),
    checker: ServerChecker(client: server.client),
    commonPasswords: CommonPasswords({}),
  );
}

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-settings'));
  tearDown(() => dir.delete(recursive: true));

  Future<PersonalVault> openVault(WidgetTester tester) async => (await tester.runAsync(() async {
    final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await v.load();
    await v.create(password);
    return v;
  }))!;

  test("this device's settings survive a restart, and a file from elsewhere never stops the app", () async {
    final file = File('${dir.path}/settings.json');
    final store = DeviceSettingsStore(resolveFile: () async => file);
    await store.load();
    expect(store.value, const DeviceSettings());
    await store.update(
      const DeviceSettings(
        locale: Locale('he'),
        themeMode: ThemeMode.dark,
        backgroundLock: BackgroundLock.never,
        blockScreenshots: true,
        filesView: FolderView(showHidden: true, sortBy: SortBy.modified, reversed: true),
        textEditor: 'C:/Tools/Code.exe',
        forwardsAtStart: {'f1', 'f2'},
        toldBackgroundLimits: true,
      ),
    );
    final again = DeviceSettingsStore(resolveFile: () async => file);
    await again.load();
    expect(again.value, store.value);

    await file.writeAsString('{"locale": "fr", "theme": "neon", "background_lock": 7, "block_screenshots": "yes"}');
    await again.load();
    expect(again.value, const DeviceSettings());
    await file.writeAsString('not json');
    await again.load();
    expect(again.value, const DeviceSettings().copyWith(sessionLogDays: () => null), reason: 'no log is deleted then');
  });

  test('two changes at once both arrive, and the last one is on disk', () async {
    final file = File('${dir.path}/settings.json');
    final store = DeviceSettingsStore(resolveFile: () async => file);
    await Future.wait([
      for (final by in SortBy.values)
        for (final reversed in [false, true])
          store.update(
            store.value.copyWith(
              filesView: FolderView(sortBy: by, reversed: reversed),
            ),
          ),
    ]);
    final again = DeviceSettingsStore(resolveFile: () async => file);
    await again.load();
    expect(again.value.filesView, const FolderView(sortBy: SortBy.kind, reversed: true));
  });

  test('a change that did not reach the disk is written when it is saved again', () async {
    final file = File('${dir.path}/settings.json');
    var full = true;
    final store = DeviceSettingsStore(
      resolveFile: () async => full ? throw const FileSystemException('disk full') : file,
    );
    final changed = store.value.copyWith(terminalEditor: () => 'vim');
    await expectLater(store.update(changed), throwsA(isA<FileSystemException>()));
    full = false;
    await store.update(changed);
    final again = DeviceSettingsStore(resolveFile: () async => file);
    await again.load();
    expect(again.value.terminalEditor, 'vim');
  });

  test('the files settings survive a restart, and wrong ones fall back', () {
    const files = DeviceSettings(
      downloadFolder: r'D:\Down',
      downloadFolderName: 'Down',
      openWith: {'txt': r'C:\editor.exe'},
      filesSplit: 0.7,
      filesOnePane: true,
    );
    expect(DeviceSettings.fromJson(files.toJson()), files);
    expect(
      DeviceSettings.fromJson({
        'download_folder': 7,
        'open_with': {'txt': 1},
        'files_split': 'wide',
        'files_one_pane': 'no',
      }),
      const DeviceSettings(),
    );
    expect(DeviceSettings.fromJson({'files_split': 9}).filesSplit, 0.8);

    final keys = DeviceSettings(shortcuts: const AppShortcuts().change(AppCommand.lock, const []));
    expect(DeviceSettings.fromJson(keys.toJson()), keys);
    expect(DeviceSettings.fromJson(const {}).shortcuts, const AppShortcuts());
  });

  testWidgets('the files page shows the download folder and the programs, and a change made elsewhere arrives', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await openVault(tester);
    final store = DeviceSettingsStore(
      initial: const DeviceSettings(downloadFolder: '/down', openWith: {'sql': '/bin/sql', 'txt': '/bin/edit'}),
    );
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: store, sync: services(vault), initial: SettingsCategory.files)),
    );
    await tester.pumpAndSettle();
    expect(find.text('/down'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('resetDownloadFolder')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('removeProgram-sql')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('removeProgram-sql')));
    await tester.pumpAndSettle();
    expect(store.value.openWith, hasLength(2), reason: 'nothing is stored before saving');
    await tester.tap(find.byKey(const ValueKey('saveSettings')));
    await tester.until(() => find.byKey(const ValueKey('saveBar')).evaluate().isEmpty, 'the settings to be saved');
    await tester.pumpAndSettle();
    expect(store.value.downloadFolder, isNull);
    expect(store.value.openWith, {'txt': '/bin/edit'});

    await store.update(store.value.copyWith(openWith: {'log': '/bin/less'}));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('program-log')), findsOneWidget);
    expect(find.byKey(const ValueKey('saveBar')), findsNothing);
    expect(find.text('Settings saved'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('removeProgram-log')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saveBar')), findsOneWidget);
    expect(find.text('Settings saved'), findsNothing, reason: 'the message would lie over the save bar');
  });

  testWidgets('saving a setting keeps what the files remembered meanwhile', (tester) async {
    final vault = await openVault(tester);
    final store = DeviceSettingsStore();
    final draft = SettingsDraft(vault, store)..setDevice(store.value.copyWith(terminalEditor: () => 'vim'));
    addTearDown(draft.dispose);
    await store.update(
      store.value.copyWith(
        openWith: {'log': '/bin/less'},
        filesView: const FolderView(showHidden: true),
        forwardsAtStart: {'f1'},
      ),
    );
    await draft.save();
    expect((store.value.terminalEditor, store.value.filesView.showHidden), ('vim', true));
    expect(store.value.openWith, {'log': '/bin/less'});
    expect(store.value.forwardsAtStart, {'f1'});
  });

  testWidgets('whether session logs are saved, and for how long, is chosen on a phone and holds once it is saved', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await openVault(tester);
    final store = DeviceSettingsStore();
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: store, sync: services(vault), mobileOptions: true)),
    );
    await tester.tap(find.byKey(const ValueKey('settings-logs')));
    await tester.pumpAndSettle();
    final days = find.byKey(const ValueKey('sessionLogDays'));
    await tester.scrollUntilVisible(days, 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.byKey(const ValueKey('sessionLogs')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sessionLogs')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(days);
    await tester.pumpAndSettle();
    await tester.tap(days);
    await tester.pumpAndSettle();
    await tester.tap(find.text('After 90 days').last);
    await tester.pumpAndSettle();
    expect((store.value.sessionLogs, store.value.sessionLogDays), (false, 30), reason: 'nothing is stored yet');
    await tester.tap(find.byKey(const ValueKey('saveSettings')));
    await tester.until(() => find.byKey(const ValueKey('saveBar')).evaluate().isEmpty, 'the settings to be saved');
    expect((store.value.sessionLogs, store.value.sessionLogDays), (true, 90));
  });

  testWidgets('the post-quantum key exchange is on, and can be turned off for all devices', (tester) async {
    final vault = await openVault(tester);
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: DeviceSettingsStore(), sync: services(vault), mobileOptions: true)),
    );
    await tester.tap(find.byKey(const ValueKey('settings-connections')));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('postQuantumSwitch'));
    await tester.scrollUntilVisible(toggle, 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('saveSettings')));
    await tester.until(() => find.byKey(const ValueKey('saveBar')).evaluate().isEmpty, 'the settings to be saved');
    expect(vault.preferences.postQuantum, isFalse);
    final stored = vault.preferences.dataJson();
    expect(PreferencesEntry.fromJson(PreferencesEntry.fixedId, stored).postQuantum, isFalse);
  });

  test('logs turned on from the logs page stay on when other changes are saved', () async {
    final store = DeviceSettingsStore();
    final draft = SettingsDraft(await newVault([]), store)..setDevice(store.value.copyWith(sessionLogDays: () => 7));
    addTearDown(draft.dispose);
    await store.update(store.value.copyWith(sessionLogs: true));
    expect(draft.device.sessionLogs, isTrue);
    await draft.save();
    expect((store.value.sessionLogs, store.value.sessionLogDays), (true, 7));
  });

  test('a synced lock time is only ever one of the choices', () {
    PreferencesEntry from(Object? minutes) =>
        PreferencesEntry.fromJson(PreferencesEntry.fixedId, {'auto_lock_minutes': minutes});
    expect(from(30).autoLock, const Duration(minutes: 30));
    for (final bad in [0, 7, 100000, -1, '15', null]) {
      expect(from(bad).autoLock, const Duration(minutes: 15), reason: '$bad');
    }
  });

  test('a lock time of hours reads as one hour in an older version, whose own choice then wins', () {
    PreferencesEntry from(Map<String, dynamic> stored) => PreferencesEntry.fromJson(PreferencesEntry.fixedId, stored);
    for (final minutes in [240, 480, 720]) {
      final stored = PreferencesEntry(autoLockMinutes: minutes).dataJson();
      expect(stored['auto_lock_minutes'], 60);
      expect(from(stored).autoLock, Duration(minutes: minutes));
      expect(from({...stored, 'auto_lock_minutes': 5}).autoLock, const Duration(minutes: 5));
      expect(from({...stored, 'auto_lock_longer_minutes': 100000}).autoLock, const Duration(hours: 1));
    }
    expect(const PreferencesEntry(autoLockMinutes: 30).dataJson()['auto_lock_longer_minutes'], isNull);
  });

  testWidgets('a setting changed on another device shows here, and never replaces what is being edited', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final draft = SettingsDraft(vault, DeviceSettingsStore());
    await tester.runAsync(() => vault.put(vault.preferences.copyWith(fontSize: 18)));
    expect((draft.dirty, draft.prefs.fontSize), (false, 18));

    draft.setPrefs(draft.prefs.copyWith(fontSize: 20));
    await tester.runAsync(() => vault.put(vault.preferences.copyWith(fontSize: 12)));
    expect((draft.dirty, draft.prefs.fontSize), (true, 20));

    await tester.runAsync(() => vault.put(vault.preferences.copyWith(scrollback: 5000)));
    await tester.runAsync(draft.save);
    expect((vault.preferences.fontSize, vault.preferences.scrollback), (20, 5000));
    draft.dispose();
  });

  for (final failing in ['the vault', 'the settings of this device']) {
    test(
      'a preference that was not saved because $failing could not be written is not in use, nor saved later',
      () async {
        final vault = await newVault([], password: password);
        final atVault = failing == 'the vault';
        var full = !atVault;
        final store = DeviceSettingsStore(
          resolveFile: () async =>
              full ? throw const FileSystemException('disk full') : File('${dir.path}/settings.json'),
        );
        final vaultFile = await vault.resolveFile();
        final inTheWay = atVault ? await Directory('${vaultFile.path}.$pid.tmp').create() : null;
        final draft = SettingsDraft(vault, store);
        addTearDown(draft.dispose);
        draft
          ..setPrefs(draft.prefs.copyWith(autoLockMinutes: () => 60))
          ..setDevice(draft.device.copyWith(themeMode: ThemeMode.dark));
        await expectLater(draft.save(), throwsA(isA<FileSystemException>()));
        expect(vault.preferences.autoLockMinutes, isNull);
        expect((draft.dirty, draft.prefs.autoLockMinutes), (true, 60));

        draft.reset();
        expect((draft.dirty, draft.prefs.autoLockMinutes, draft.device.themeMode), (false, null, ThemeMode.system));
        await vault.flush();
        await inTheWay?.delete();
        full = false;
        await vault.put(const SnippetEntry(id: 's', name: 'Disk', command: 'df'));
        vault.lock();
        await vault.unlock(password);
        expect(vault.preferences.autoLockMinutes, isNull);
        draft.setPrefs(draft.prefs.copyWith(autoLockMinutes: () => 60));
        await draft.save();
        expect((draft.dirty, vault.preferences.autoLockMinutes), (false, 60));
      },
    );
  }

  for (final failing in ['the vault', 'the settings of this device']) {
    test('a preference that could not be saved to $failing is not in use after a lock in the middle', () async {
      final vault = await newVault([], password: password);
      final atVault = failing == 'the vault';
      final store = DeviceSettingsStore(
        resolveFile: () async => atVault ? File('${dir.path}/settings.json') : throw const FileSystemException('full'),
      );
      if (atVault) await Directory('${(await vault.resolveFile()).path}.$pid.tmp').create();
      final draft = SettingsDraft(vault, store);
      addTearDown(draft.dispose);
      draft
        ..setPrefs(draft.prefs.copyWith(autoLockMinutes: () => 60))
        ..setDevice(draft.device.copyWith(themeMode: ThemeMode.dark));
      final saving = expectLater(draft.save(), throwsA(isA<FileSystemException>()));
      vault.lock();
      await saving;
      await vault.unlock(password);
      expect((vault.preferences.autoLockMinutes, store.value.themeMode), (null, ThemeMode.system));
    });
  }

  test('settings that were saved while the vault locked are in use after it opens', () async {
    final vault = await newVault([], password: password);
    final store = DeviceSettingsStore(resolveFile: () async => File('${dir.path}/settings.json'));
    final draft = SettingsDraft(vault, store);
    addTearDown(draft.dispose);
    draft
      ..setPrefs(draft.prefs.copyWith(autoLockMinutes: () => 60))
      ..setDevice(draft.device.copyWith(themeMode: ThemeMode.dark));
    final saving = draft.save();
    vault.lock();
    await saving;
    await vault.unlock(password);
    expect((vault.preferences.autoLockMinutes, store.value.themeMode), (60, ThemeMode.dark));
  });

  test(
    'a setting of this device changed while others are written is kept, and none is told before it is saved',
    () async {
      final file = File('${dir.path}/settings.json');
      final store = DeviceSettingsStore(resolveFile: () async => file);
      final onDisk = <bool>[];
      final draft = SettingsDraft(await newVault([]), store)..setDevice(store.value.copyWith(sessionLogDays: () => 7));
      addTearDown(draft.dispose);
      final saving = draft.save();
      final other = store.update(store.value.copyWith(sessionLogs: true));
      store.addListener(() => onDisk.add(file.readAsStringSync().contains('"session_log_days":7')));
      await Future.wait([saving, other]);
      expect(onDisk, [true]);
      final again = DeviceSettingsStore(resolveFile: () async => file);
      await again.load();
      for (final value in [store.value, again.value]) {
        expect((value.sessionLogs, value.sessionLogDays), (true, 7));
      }
    },
  );

  test('words added to the same colour on two devices are both kept, also when neither had words of its own', () async {
    final vault = await newVault([]);
    final draft = SettingsDraft(vault, DeviceSettingsStore());
    addTearDown(draft.dispose);
    const usual = KeywordRules.defaultErrors;
    draft.setPrefs(draft.prefs.copyWith(highlightErrors: [...usual.skip(1), 'broken']));
    await vault.put(vault.preferences.copyWith(highlightErrors: [...usual, 'lost']));
    await draft.save();
    expect(vault.preferences.highlightErrors, [...usual.skip(1), 'lost', 'broken']);
  });

  testWidgets('the editor in the terminal is a text that is saved or put back with the page', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Finder byKey(String key) => find.byKey(ValueKey(key));
    final vault = await openVault(tester);
    final store = DeviceSettingsStore();
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: store, sync: services(vault), initial: SettingsCategory.files)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(byKey('terminalEditor'), 'nano -w ');
    await tester.pumpAndSettle();
    await tester.tap(byKey('discardSettings'));
    await tester.pumpAndSettle();
    expect(find.text('nano -w '), findsNothing);
    await tester.enterText(byKey('terminalEditor'), 'nano -w ');
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveSettings'));
    await tester.until(() => byKey('saveBar').evaluate().isEmpty, 'the settings to be saved');
    expect(store.value.terminalEditor, 'nano -w');
    expect(DeviceSettings.fromJson(store.value.toJson()).terminalEditor, 'nano -w');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('terminalEditor'), ' ');
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveSettings'));
    await tester.until(() => byKey('saveBar').evaluate().isEmpty, 'the settings to be saved');
    expect(store.value.terminalEditor, isNull);
  });

  testWidgets('the words of a colour are put back with the page, also after a comma', (tester) async {
    tester.view.physicalSize = const Size(1280, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Finder byKey(String key) => find.byKey(ValueKey(key));
    final vault = await openVault(tester);
    final store = DeviceSettingsStore();
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: store, sync: services(vault), initial: SettingsCategory.terminalLook)),
    );
    await tester.pumpAndSettle();
    final field = find.descendant(of: byKey('highlightErrors'), matching: find.byType(TextField));
    final scroll = find.byType(Scrollable).last;
    await tester.scrollUntilVisible(byKey('highlightErrors'), 200, scrollable: scroll);
    await tester.pumpAndSettle();
    String shown() => tester.widget<TextField>(field).controller!.text;
    final before = shown();
    await tester.enterText(field, 'broken, ');
    await tester.pumpAndSettle();
    expect(shown(), 'broken, ', reason: 'the next word follows');
    await tester.tap(byKey('discardSettings'));
    await tester.pumpAndSettle();
    expect(shown(), before);
    await tester.enterText(field, 'broken, lost');
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveSettings'));
    await tester.until(() => byKey('saveBar').evaluate().isEmpty, 'the settings to be saved');
    expect(vault.preferences.highlightErrors, ['broken', 'lost']);
    expect(shown(), 'broken, lost');
  });

  testWidgets('a phone that limits the app in the background says so, until it no longer does', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    backgroundConnectionsSupported = true;
    addTearDown(() => backgroundConnectionsSupported = Platform.isAndroid);
    var limited = true;
    final asked = <String>[];
    const channel = MethodChannel('tildeck/background');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return call.method == 'limitedInBackground' ? limited : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final row = find.byKey(const ValueKey('backgroundLimits'));
    final vault = await openVault(tester);
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: DeviceSettingsStore(), sync: services(vault), mobileOptions: true)),
    );
    await tester.tap(find.byKey(const ValueKey('settings-connections')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    expect(asked.last, 'openAppSettings');
    limited = false;
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(row, findsNothing);
  });

  testWidgets('settings that did not reach the disk say so, stay to be saved again, and are not in use meanwhile', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final file = File('${dir.path}/settings.json');
    var full = true;
    final store = DeviceSettingsStore(
      resolveFile: () async => full ? throw const FileSystemException('disk full') : file,
    );
    await tester.pumpWidget(app(SettingsPage(vault: vault, settings: store, sync: services(vault))));
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('saveBar'));
    final notSaved = find.text('The settings could not be saved. Check that there is free space and try again.');
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('saveSettings')));
    await tester.until(() => notSaved.evaluate().isNotEmpty, 'the message that nothing was saved');
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    expect(store.value.themeMode, ThemeMode.system);
    expect(tester.widget<SegmentedButton<ThemeMode>>(find.byKey(const ValueKey('themeChoice'))).selected, {
      ThemeMode.dark,
    });

    full = false;
    await tester.tap(find.byKey(const ValueKey('saveSettings')));
    await tester.until(() => find.text('Settings saved').evaluate().isNotEmpty, 'the settings to be saved');
    expect(bar, findsNothing);
    expect(store.value.themeMode, ThemeMode.dark);
    expect(file.readAsStringSync(), contains('"theme":"dark"'));
  });

  testWidgets('settings are saved together with one bar, or put back', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await openVault(tester);
    final store = DeviceSettingsStore();
    await tester.pumpWidget(app(SettingsPage(vault: vault, settings: store, sync: services(vault))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saveBar')), findsNothing);

    // A change in one group and another in a second group: one bar.
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saveBar')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-security')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('autoLock-5')));
    await tester.pumpAndSettle();
    expect(store.value.themeMode, ThemeMode.system, reason: 'nothing is stored before saving');
    expect(vault.preferences.autoLockMinutes, isNull);

    // Put back: nothing changed.
    await tester.tap(find.byKey(const ValueKey('discardSettings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saveBar')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-general')));
    await tester.pumpAndSettle();
    expect(tester.widget<SegmentedButton<ThemeMode>>(find.byKey(const ValueKey('themeChoice'))).selected, {
      ThemeMode.system,
    });

    // Saved: this device's settings and the vault's preferences.
    await tester.tap(find.text('Dark'));
    await tester.tap(find.byKey(const ValueKey('settings-security')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('autoLock-5')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('saveSettings')));
    await tester.until(() => find.byKey(const ValueKey('saveBar')).evaluate().isEmpty, 'the settings to be saved');
    await tester.pumpAndSettle();
    expect(store.value.themeMode, ThemeMode.dark);
    expect(vault.preferences.autoLockMinutes, 5);
    expect(find.byKey(const ValueKey('saveBar')), findsNothing);

    // Phone-only options stay off the desktop.
    expect(find.byKey(const ValueKey('blockScreenshots')), findsNothing);
  });

  testWidgets('on a phone the list of settings says that a change is not saved, and saves it', (tester) async {
    final vault = await openVault(tester);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, sync: services(vault), settings: DeviceSettingsStore(), mobileOptions: true)),
    );
    final bar = find.byKey(const ValueKey('saveBar'));
    expect(bar, findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-general')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(bar, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discardSettings')));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('on Windows a computer can be set never to lock, without changing the lock time of the others', (
    tester,
  ) async {
    final vault = await openVault(tester);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => vault.put(vault.preferences.copyWith(autoLockMinutes: () => 5)));
    final file = File('${dir.path}/settings.json');
    final store = DeviceSettingsStore(resolveFile: () async => file);
    Widget page({required bool neverLockOption}) => app(
      SettingsPage(
        key: ValueKey(neverLockOption),
        vault: vault,
        settings: store,
        sync: services(vault),
        initial: SettingsCategory.security,
        neverLockOption: neverLockOption,
      ),
    );
    final never = find.byKey(const ValueKey('autoLock-never')), five = find.byKey(const ValueKey('autoLock-5'));
    bool selected(Finder chip) => tester.widget<ChoiceChip>(chip).selected;
    Future<void> choose(Finder chip) async {
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('saveSettings')));
      await tester.until(() => find.byKey(const ValueKey('saveBar')).evaluate().isEmpty, 'the settings to be saved');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(page(neverLockOption: false));
    await tester.pumpAndSettle();
    expect(never, findsNothing);

    await tester.pumpWidget(page(neverLockOption: true));
    await tester.pumpAndSettle();
    expect((selected(never), selected(five)), (false, true));
    await tester.tap(find.byKey(const ValueKey('autoLock-720')));
    await tester.pumpAndSettle();
    await choose(never);
    expect((selected(never), selected(five)), (true, false));
    expect(vault.preferences.autoLockMinutes, 5);
    final reopened = DeviceSettingsStore(resolveFile: () async => file);
    await tester.runAsync(reopened.load);
    expect(reopened.value.neverAutoLock, isTrue);

    await choose(five);
    expect((selected(never), selected(five)), (false, true));
    expect((store.value.neverAutoLock, vault.preferences.autoLockMinutes), (false, 5));
  });

  testWidgets('never, chosen after another lock time that was not saved, leaves an unset lock time unset', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final draft = SettingsDraft(vault, DeviceSettingsStore());
    draft.setPrefs(draft.prefs.copyWith(autoLockMinutes: () => 720));
    draft.neverAutoLock();
    await tester.runAsync(draft.save);
    expect(draft.store.value.neverAutoLock, isTrue);
    expect(vault.preferences.autoLockMinutes, isNull);
    draft.dispose();
  });

  test('settings are read from their earlier place until they are written to the new one', () async {
    final before = File('${dir.path}/roaming.json'), local = File('${dir.path}/local/settings.json');
    await before.writeAsString('{"theme": "dark", "forwards_at_start": []}');
    DeviceSettingsStore store() =>
        DeviceSettingsStore(resolveFile: () async => local, resolveEarlierFile: () async => before);
    final first = store();
    await first.load();
    expect(first.value, const DeviceSettings(themeMode: ThemeMode.dark, forwardsAtStart: {}));
    expect(await local.exists(), isFalse);
    await first.update(first.value.copyWith(themeMode: ThemeMode.light, neverAutoLock: true));
    expect(await before.readAsString(), isNot(contains('never_auto_lock')));

    final again = store();
    await again.load();
    expect((again.value.themeMode, again.value.neverAutoLock), (ThemeMode.light, true));
  });

  testWidgets("the vault locks after the preferences' time without activity", (tester) async {
    final vault = await openVault(tester);
    await tester.runAsync(() => vault.put(vault.preferences.copyWith(autoLockMinutes: () => 5)));
    await tester.pumpWidget(
      app(
        VaultGate(
          vault: vault,
          commonPasswords: CommonPasswords({}),
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(minutes: 4, seconds: 50));
    expect(vault.status, VaultStatus.unlocked);
    await tester.pump(const Duration(seconds: 11));
    expect(vault.status, VaultStatus.locked);
  });

  testWidgets('going to the background locks as this device is set to', (tester) async {
    final vault = await openVault(tester);
    final store = DeviceSettingsStore(initial: const DeviceSettings(backgroundLock: BackgroundLock.never));
    await tester.pumpWidget(
      app(
        VaultGate(
          vault: vault,
          settings: store,
          commonPasswords: CommonPasswords({}),
          unlocked: (_) => const Scaffold(body: Text('open')),
        ),
      ),
    );
    void away() {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    void back() {
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    away();
    back();
    expect(vault.status, VaultStatus.unlocked, reason: 'never');

    await store.update(const DeviceSettings(backgroundLock: BackgroundLock.immediately));
    away();
    expect(vault.status, VaultStatus.locked, reason: 'immediately');
    back();
  });

  testWidgets('the key bar is arranged with the other settings, saved with their bar, and restored', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Finder byKey(String key) => find.byKey(ValueKey(key));
    final vault = await openVault(tester);
    await tester.pumpWidget(
      app(SettingsPage(vault: vault, settings: DeviceSettingsStore(), sync: services(vault), mobileOptions: true)),
    );
    await tester.tap(byKey('settings-typing'));
    await tester.pumpAndSettle();
    Future<void> tapInList(String key) async {
      await tester.scrollUntilVisible(byKey(key), 200, scrollable: find.byType(Scrollable).last);
      await tester.ensureVisible(byKey(key));
      await tester.pumpAndSettle();
      await tester.tap(byKey(key));
      await tester.pumpAndSettle();
    }

    await tester.scrollUntilVisible(byKey('volumeUpKey'), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(byKey('volumeUpKey'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('volumeUpKey'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => vault.put(vault.preferences.copyWith(scrollback: 5000)));
    await tester.tap(byKey('keypad-control'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('pad-ctrl+b'));
    await tester.pumpAndSettle();
    await tapInList('volumeDownKey');
    await tester.tap(byKey('choose-snippets'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: byKey('volumeDownKey'), matching: find.text('Snippets')), findsOneWidget);
    await tapInList('shakeKey');
    await tester.scrollUntilVisible(byKey('chooseText'), 60, scrollable: find.byType(Scrollable).first);
    await tester.enterText(byKey('chooseText'), 'uptime');
    await tester.tap(byKey('chooseTextDone'));
    await tester.pumpAndSettle();
    await tapInList('volumeDownKey');
    await tester.tap(byKey('choose-off'));
    await tester.pumpAndSettle();
    await tapInList('gestureDoubleTapTab');
    await tapInList('editKeyBar');
    await tester.tap(byKey('keyGroupShown-arrows'));
    await tester.pumpAndSettle();
    final handle = find.descendant(of: byKey('keyGroup-symbols'), matching: find.byIcon(Icons.drag_indicator_rounded));
    final drag = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await tester.pumpAndSettle();

    await tapInList('newKeyGroup');
    await tester.enterText(byKey('keyGroupName'), 'tmux');
    await tester.enterText(byKey('keyGroupText'), 'tmux ls');
    await tester.tap(byKey('keyGroupAddText'));
    await tester.tap(byKey('pad-f12'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('keyGroupDone'));
    await tester.pumpAndSettle();
    expect(vault.preferences.keyBar, isNull, reason: 'nothing is stored before saving');

    Future<void> save() async {
      await tester.tap(byKey('saveSettings'));
      await tester.until(() => byKey('saveBar').evaluate().isEmpty, 'the settings to be saved');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }

    await save();
    expect(
      (vault.preferences.volumeUpKey, vault.preferences.volumeDownKey, vault.preferences.shakeKey),
      ('ctrl+b', '', 'text:uptime'),
    );
    expect(vault.preferences.scrollback, 5000, reason: 'another device saved it while the keys were shown');
    final layout = KeyBarLayout.fromJson(vault.preferences.keyBar);
    expect(vault.preferences.gestureDoubleTapTab, isFalse);
    expect(layout.groups.first.id, 'symbols');
    expect(layout.shown.map((g) => g.id), isNot(contains('arrows')));
    expect(layout.groups.last.name, 'tmux');
    expect(layout.groups.last.keys, ['text:tmux ls', 'f12']);

    await tester.tap(byKey('restoreKeyBar'));
    await tester.pumpAndSettle();
    expect(byKey('saveBar'), findsOneWidget);
    await save();
    expect(KeyBarLayout.fromJson(vault.preferences.keyBar).toJson(), KeyBarLayout.standard.toJson());
  });
}
