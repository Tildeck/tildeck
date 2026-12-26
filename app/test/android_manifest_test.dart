import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
  String activity(String name) =>
      RegExp('<activity\\s+android:name="\\.$name".*?</activity>', dotAll: true).firstMatch(manifest)![0]!;

  test('no change of the keyboard, the screen, or the system settings starts the window again', () {
    final handled = RegExp('configChanges="([^"]+)"').firstMatch(activity('MainActivity'))![1]!.split('|');
    expect(
      handled,
      containsAll([
        for (final flutterAsksFor in [
          'orientation',
          'keyboardHidden',
          'keyboard',
          'screenSize',
          'smallestScreenSize',
          'locale',
          'layoutDirection',
          'fontScale',
          'screenLayout',
          'density',
          'uiMode',
        ])
          flutterAsksFor,
        for (final hardwareKeyboardOrMouse in ['navigation', 'touchscreen']) hardwareKeyboardOrMouse,
        for (final systemSettings in ['colorMode', 'fontWeightAdjustment', 'grammaticalGender']) systemSettings,
      ]),
    );
  });

  test('ssh and telnet links open Tildeck', () {
    expect(activity('LinkActivity'), allOf(contains('scheme="ssh"'), contains('scheme="telnet"')));
  });

  test('no other app can start the connection of a home screen shortcut', () {
    expect(activity('ShortcutActivity'), allOf(contains('exported="false"'), isNot(contains('intent-filter'))));
  });

  test('security keys work over NFC, and a phone without NFC or USB can still install Tildeck', () {
    expect(manifest, contains('android.permission.NFC'));
    for (final feature in ['nfc', 'usb.host']) {
      expect(manifest, contains('"android.hardware.$feature" android:required="false"'));
    }
  });

  test('open connections keep the phone awake', () {
    expect(manifest, contains('android.permission.WAKE_LOCK'));
  });

  test('the languages of the app are the ones Android offers for it', () {
    expect(manifest, contains('android:localeConfig="@xml/locales_config"'));
    final offered = RegExp(
      'android:name="([^"]+)"',
    ).allMatches(File('android/app/src/main/res/xml/locales_config.xml').readAsStringSync()).map((m) => m[1]).toSet();
    expect(offered, {for (final locale in AppLocalizations.supportedLocales) locale.languageCode});
  });

  test('no permission that Google Play restricts is asked for', () {
    expect(manifest, isNot(contains('REQUEST_IGNORE_BATTERY_OPTIMIZATIONS')));
    expect(manifest, isNot(contains('SYSTEM_ALERT_WINDOW')));
  });
}
