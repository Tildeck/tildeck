import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';
import 'waits.dart';

final _vaults = <PersonalVault>{};

Future<PersonalVault> newVault(List<VaultEntry> entries, {String? password}) async {
  final dir = await Directory.systemTemp.createTemp('tildeck-hosts');
  addTearDown(() => dir.delete(recursive: true));
  final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
  await vault.load();
  await vault.create(password ?? testSecret());
  await vault.putAll(entries);
  savedWith(vault);
  return vault;
}

Future<void> joinAccount(
  PersonalVault mine,
  PersonalVault account,
  String accountPassword, {
  bool bringEntries = true,
}) async {
  final keys = await account.crypto.deriveKeys(accountPassword, account.kdf);
  await mine.switchTo(
    vaultId: account.vaultId,
    kdf: account.kdf,
    wrapPw: account.wrapPw,
    vaultKey: account.crypto.unwrapVaultKey(keys.keyEncryptionKey, account.wrapPw, account.vaultId),
    account: SyncAccount(
      server: 'https://sync.example.test',
      email: 'user@example.test',
      deviceId: 'd',
      deviceName: 'n',
      token: testSecret(),
    ),
    records: account.storedRecords,
    cursor: 1,
    bringEntries: bringEntries,
  );
  keys.dispose();
}

void savedWith(PersonalVault vault) {
  _vaults.add(vault);
  addTearDown(() => _vaults.remove(vault));
}

HostEntry sampleHost(String id, {String? name, String group = '', List<String> tags = const []}) => HostEntry(
  id: id,
  name: name ?? id,
  group: group,
  tags: tags,
  host: '$id.example.com',
  username: 'ops',
  password: testSecret(),
);

Widget localized(Widget child, {String locale = 'en'}) => MaterialApp(
  theme: buildTheme(Brightness.light),
  locale: Locale(locale),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: child,
);

const desktopWindow = Size(1600, 1000);
const phoneScreen = Size(400, 1400);

extension HostsTester on WidgetTester {
  void window(Size size) {
    view.physicalSize = size;
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
  }

  Future<PersonalVault> vaultWith(List<VaultEntry> entries) async => (await runAsync(() => newVault(entries)))!;

  Future<List<ConnectionTarget>> showHosts(
    PersonalVault vault, {
    bool desktop = true,
    ValueChanged<List<HostPlace>>? onConnectAll,
  }) async {
    window(desktop ? desktopWindow : phoneScreen);
    final opened = <ConnectionTarget>[];
    await pumpWidget(
      localized(
        Scaffold(
          body: HostsPage(vault: vault, desktop: desktop, onConnect: opened.add, onConnectAll: onConnectAll),
        ),
      ),
    );
    await pumpAndSettle();
    return opened;
  }

  Future<void> tapHolding(LogicalKeyboardKey key, String target) async {
    await sendKeyDownEvent(key);
    await tap(byKey(target));
    await sendKeyUpEvent(key);
    await pumpAndSettle();
  }

  Future<void> selectAllWithKeys() async {
    await sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await sendKeyEvent(LogicalKeyboardKey.keyA);
    await sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpAndSettle();
  }

  Future<void> dragWithMouse(String from, String to) async {
    final drag = await startGesture(getCenter(byKey(from)), kind: PointerDeviceKind.mouse);
    await pump();
    await drag.moveBy(const Offset(10, -10));
    await pump();
    await drag.moveTo(getCenter(byKey(to)));
    await pump();
    await pump();
    await drag.up();
    await saved();
  }

  Future<void> tapKey(String key) async {
    await tap(find.byKey(ValueKey(key)).last);
    await saved();
  }

  Future<void> saved() async {
    await pump(const Duration(milliseconds: 20));
    for (final vault in _vaults) {
      await untilSaved(vault);
    }
    await until(() => find.byType(CircularProgressIndicator).evaluate().isEmpty, 'the work in progress');
    await pumpAndSettle();
  }

  Future<void> untilUnlocked(PersonalVault vault, String password) async {
    await untilDone(() => vault.unlock(password), 'the vault to open');
    await pumpAndSettle();
  }

  Future<void> type(String key, String text) async {
    await enterText(find.byKey(ValueKey(key)).last, text);
    await pumpAndSettle();
  }

  Future<void> choose(String field, String option) async {
    await ensureVisible(find.byKey(ValueKey(field)));
    await pumpAndSettle();
    await tap(find.byKey(ValueKey(field)));
    await pumpAndSettle();
    await tap(find.text(option).last);
    await saved();
  }

  Future<void> openPart(String part) async {
    final header = find.descendant(of: find.byKey(ValueKey(part)), matching: find.byType(ListTile)).first;
    await ensureVisible(header);
    await pumpAndSettle();
    await tap(header);
    await pumpAndSettle();
  }
}

Finder byKey(String key) => find.byKey(ValueKey(key));
