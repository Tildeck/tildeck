import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/platform/host_shortcuts.dart';

import 'hosts_support.dart';

void main() {
  const channel = MethodChannel('tildeck/shortcuts');
  final calls = <MethodCall>[];
  var taken = true;

  setUp(() {
    calls.clear();
    taken = true;
    hostShortcutsSupported = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return taken;
    });
  });
  tearDown(() {
    hostShortcutsSupported = Platform.isAndroid;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> showMenuOfWeb(WidgetTester tester) async {
    final vault = (await tester.runAsync(() => newVault([sampleHost('web', name: 'Secret web')])))!;
    await tester.showHosts(vault, desktop: false);
    await tester.tapKey('hostMenu-web');
    await tester.pumpAndSettle();
  }

  testWidgets('a host goes to the home screen with the typed name and its id only', (tester) async {
    await showMenuOfWeb(tester);
    await tester.tapKey('hostHomeScreen');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('newName'))).controller!.text, isEmpty);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('confirmName'))).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('newName')), 'Shop');
    await tester.pump();
    await tester.tapKey('confirmName');
    await tester.pumpAndSettle();
    expect(calls.last.method, 'pin');
    expect(calls.last.arguments, {'host': 'web', 'name': 'Shop'});
  });

  testWidgets('a home screen that takes no shortcuts says so before a name is asked', (tester) async {
    taken = false;
    await showMenuOfWeb(tester);
    await tester.tapKey('hostHomeScreen');
    await tester.pumpAndSettle();
    expect(find.text('The home screen of this device does not take shortcuts.'), findsOneWidget);
    expect(find.byKey(const ValueKey('newName')), findsNothing);
    expect([for (final call in calls) call.method], ['available']);
  });

  testWidgets('a shortcut that Android refuses to make says so', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pin') throw PlatformException(code: 'error', message: 'java.lang.IllegalStateException');
      return true;
    });
    await showMenuOfWeb(tester);
    await tester.tapKey('hostHomeScreen');
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('newName')), 'Shop');
    await tester.pump();
    await tester.tapKey('confirmName');
    await tester.pumpAndSettle();
    expect(find.text('The home screen of this device does not take shortcuts.'), findsOneWidget);
  });

  testWidgets('a computer does not offer the home screen', (tester) async {
    hostShortcutsSupported = false;
    await showMenuOfWeb(tester);
    expect(find.byKey(const ValueKey('hostDuplicate')), findsOneWidget);
    expect(find.byKey(const ValueKey('hostHomeScreen')), findsNothing);
  });
}
