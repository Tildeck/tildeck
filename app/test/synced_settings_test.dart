import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/folder_view.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/settings/synced_settings.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/settings_page.dart' show SettingsDraft;
import 'package:tildeck/vault/models.dart';

import 'fake_sync_server.dart';
import 'sync_test.dart' show Device, devices, dir, firstDevice, password, secondDevice, server;

void main() {
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-synced-settings');
    server = FakeSyncServer();
  });

  tearDown(() async {
    for (final device in devices) {
      await device.engine.idle;
      await device.vault.flush();
    }
    devices.clear();
    await dir.delete(recursive: true);
  });

  Future<DeviceSettingsStore> settingsOf(Device device, [DeviceSettings initial = const DeviceSettings()]) async {
    final store = DeviceSettingsStore(initial: initial);
    addTearDown(SyncedSettings(device.vault, store).stop);
    await store.loaded;
    await pumpEventQueue();
    return store;
  }

  Map<String, Object?>? saved(Device device, SyncedSetting setting) =>
      device.vault.entry<AppSettingEntry>(setting.id)?.values;

  Future<void> change(Device device, DeviceSettingsStore store, DeviceSettings Function(DeviceSettings now) to) async {
    device.clock.tick();
    await store.update(to(store.value));
    await pumpEventQueue();
    await device.vault.flush();
  }

  test('a setting changed on one device reaches the other, and what belongs to one device does not', () async {
    final a = await firstDevice(), b = await secondDevice(a);
    final onA = await settingsOf(a), onB = await settingsOf(b);
    await change(
      a,
      onA,
      (now) => now.copyWith(
        locale: () => const Locale('he'),
        themeMode: ThemeMode.dark,
        palette: ThemePalette.daylight,
        confirmClose: false,
        terminalEditor: () => 'nano',
        filesOnePane: true,
        filesView: const FolderView(showHidden: true, sortBy: SortBy.size, reversed: true),
        downloadFolder: () => 'D:/Downloads',
        sidebarCollapsed: true,
        neverAutoLock: true,
      ),
    );
    await a.sync();
    await b.sync();
    expect(onB.value, onA.value.copyWith(downloadFolder: () => null, sidebarCollapsed: false, neverAutoLock: false));

    await change(b, onB, (now) => now.copyWith(locale: () => null));
    await b.sync();
    await a.sync();
    expect((onA.value.locale, onA.value.themeMode, onA.value.downloadFolder), (null, ThemeMode.dark, 'D:/Downloads'));
  });

  test('a device brings what was set on it before, and never over what was already chosen', () async {
    final a = await firstDevice();
    final onA = await settingsOf(a, const DeviceSettings(locale: Locale('he'), themeMode: ThemeMode.dark));
    await a.sync();
    final b = await secondDevice(a);
    final onB = await settingsOf(
      b,
      const DeviceSettings(themeMode: ThemeMode.light, palette: ThemePalette.midnight, terminalEditor: 'vim'),
    );
    await b.sync();
    await b.sync();
    await a.sync();
    for (final settings in [onA.value, onB.value]) {
      expect((settings.locale, settings.themeMode), (const Locale('he'), ThemeMode.dark));
    }
    expect((onA.value.palette, onB.value.palette), (ThemePalette.tildeck, ThemePalette.midnight));
  });

  test('a setting changed while the vault is locked is kept, and saved once it opens', () async {
    final a = await firstDevice();
    final store = await settingsOf(a);
    await change(a, store, (now) => now.copyWith(locale: () => const Locale('he')));
    a.vault.lock();
    await change(a, store, (now) => now.copyWith(locale: () => const Locale('en')));
    await a.vault.unlock(password);
    await pumpEventQueue();
    await a.vault.flush();
    expect(store.value.locale, const Locale('en'));
    expect(saved(a, SyncedSetting.language), {'locale': 'en'});
  });

  test('settings of the device and of the vault that are saved together are both kept', () async {
    final a = await firstDevice();
    final store = await settingsOf(a);
    final draft = SettingsDraft(a.vault, store);
    addTearDown(draft.dispose);
    draft
      ..setDevice(draft.device.copyWith(themeMode: ThemeMode.dark))
      ..setPrefs(draft.prefs.copyWith(fontSize: 18));
    await draft.save();
    await pumpEventQueue();
    await a.vault.flush();
    expect(a.vault.preferences.fontSize, 18);
    expect(saved(a, SyncedSetting.theme), {'theme': 'dark'});
    expect(draft.dirty, isFalse);
  });

  test('a setting changed before the first sync takes nothing else with it', () async {
    final a = await firstDevice();
    final onA = await settingsOf(a);
    await a.vault.put(a.vault.preferences.copyWith(fontSize: 18));
    await change(a, onA, (now) => now.copyWith(themeMode: ThemeMode.dark));
    await a.sync();
    final b = await secondDevice(a);
    final onB = await settingsOf(b, const DeviceSettings(themeMode: ThemeMode.light));
    b.clock.tick(const Duration(hours: 1));
    await change(b, onB, (now) => now.copyWith(confirmClose: false));
    await b.sync();
    await a.sync();
    for (final (device, store) in [(a, onA), (b, onB)]) {
      expect((store.value.themeMode, store.value.confirmClose), (ThemeMode.dark, false));
      expect(device.vault.preferences.fontSize, 18);
    }
  });

  test('different settings changed on two devices at once are both kept', () async {
    final a = await firstDevice(), b = await secondDevice(a);
    final onA = await settingsOf(a), onB = await settingsOf(b);
    await change(a, onA, (now) => now.copyWith(themeMode: ThemeMode.dark));
    await change(b, onB, (now) => now.copyWith(terminalEditor: () => 'nano'));
    for (final device in [a, b, a]) {
      await device.sync();
    }
    for (final store in [onA, onB]) {
      expect((store.value.themeMode, store.value.terminalEditor), (ThemeMode.dark, 'nano'));
    }
  });

  test('the order of files comes from one device as a whole', () async {
    final a = await firstDevice();
    final onA = await settingsOf(a, const DeviceSettings(filesView: FolderView(sortBy: SortBy.size)));
    await a.sync();
    final b = await secondDevice(a);
    final onB = await settingsOf(b, const DeviceSettings(filesView: FolderView(reversed: true)));
    for (final device in [b, a]) {
      await device.sync();
    }
    for (final store in [onA, onB]) {
      expect(store.value.filesView, const FolderView(sortBy: SortBy.size));
    }
  });

  test('settings saved by a newer version, or that cannot be read, stay as they are', () async {
    final a = await firstDevice();
    final newer = UnknownEntry(
      id: SyncedSetting.language.id,
      type: AppSettingEntry.recordType,
      data: const {
        'values': {'locale': 'en'},
      },
      schema: VaultEntry.currentSchema + 1,
    );
    await a.vault.put(newer);
    a.vault.damaged.add(SyncedSetting.terminalEditor.id);
    final store = await settingsOf(a, const DeviceSettings(terminalEditor: 'vim'));
    await change(a, store, (now) => now.copyWith(locale: () => const Locale('he')));
    expect(store.value.locale, const Locale('he'));
    expect(a.vault.entry<UnknownEntry>(SyncedSetting.language.id)!.data, newer.data);
    expect(saved(a, SyncedSetting.terminalEditor), isNull);
  });
}
