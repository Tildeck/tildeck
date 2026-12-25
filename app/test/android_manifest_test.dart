import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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

  test('no permission that Google Play restricts is asked for', () {
    expect(manifest, isNot(contains('REQUEST_IGNORE_BATTERY_OPTIMIZATIONS')));
    expect(manifest, isNot(contains('SYSTEM_ALERT_WINDOW')));
  });
}
