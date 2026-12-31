import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/hosts_page.dart';

import 'golden_test.dart' show app, sampleVault, settle;

void main() {
  Future<void> show(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
    await tester.pumpWidget(app(vault, 'en', ThemeMode.light));
    await settle(tester);
  }

  testWidgets('a wide window has a sidebar, and every section opens in place', (tester) async {
    await show(tester, const Size(1280, 800));
    for (final (section, title) in [
      ('keys', 'Keys'),
      ('identities', 'Identities'),
      ('knownHosts', 'Known hosts'),
      ('forwards', 'Port forwarding'),
      ('snippets', 'Snippets'),
      ('history', 'History'),
      ('settings', 'Settings'),
      ('hosts', 'Hosts'),
    ]) {
      await tester.tap(find.byKey(ValueKey('nav-$section')));
      await settle(tester);
      expect(find.text(title), findsWidgets, reason: section);
      // Nothing was pushed over the sidebar: there is no way back to take.
      expect(find.byType(BackButton), findsNothing, reason: section);
      expect(find.byKey(const ValueKey('nav-hosts')), findsOneWidget);
    }
    // Every group of the settings opens in place too.
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await settle(tester);
    for (final (group, title) in [
      ('general', 'Language'),
      ('terminalLook', 'Color scheme'),
      ('typing', 'Copy on select'),
      ('connections', 'Post-quantum key exchange'),
      ('logs', 'Save session logs'),
      ('security', 'Lock after inactivity'),
      ('password', 'Change master password'),
      ('account', 'Account and sync'),
      ('shortcuts', 'Ctrl+Shift+T'),
    ]) {
      await tester.ensureVisible(find.byKey(ValueKey('settings-$group')));
      await tester.tap(find.byKey(ValueKey('settings-$group')));
      await settle(tester);
      expect(find.text(title), findsWidgets, reason: group);
      expect(find.byType(BackButton), findsNothing, reason: group);
    }
    await tester.tap(find.byKey(const ValueKey('nav-hosts')));
    await settle(tester);

    // The sidebar is the menu.
    expect(find.byKey(const ValueKey('openMenu')), findsNothing);
  });

  testWidgets('a phone upright keeps the phone layout', (tester) async {
    await show(tester, const Size(590, 900));
    expect(find.byKey(const ValueKey('nav-hosts')), findsNothing);
    expect(find.byKey(const ValueKey('placeConnections')), findsOneWidget);
    expect(find.byKey(const ValueKey('openMenu')), findsOneWidget);
  });

  testWidgets('a phone on its side keeps the phone layout', (tester) async {
    await show(tester, const Size(914, 411));
    expect(find.byKey(const ValueKey('nav-hosts')), findsNothing);
    expect(find.byKey(const ValueKey('placeConnections')), findsOneWidget);
  });

  testWidgets('a host is edited in a side panel beside the grid, and offered on a right-click', (tester) async {
    await show(tester, const Size(1440, 900));
    // Right-click a card: its menu.
    await tester.tap(find.byKey(const ValueKey('host-h3')), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hostEdit')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hostEdit')));
    await tester.pumpAndSettle();

    // The editor sits beside the grid, which stays.
    expect(find.byKey(const ValueKey('closePanel')), findsOneWidget);
    expect(find.byKey(const ValueKey('host-h1')), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('hostName')), 'Home NAS');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('saveHost')),
      300,
      scrollable: find.descendant(of: find.byType(HostEditorPage), matching: find.byType(Scrollable)).first,
    );
    // Built is not on screen: bring the button fully into view.
    await tester.ensureVisible(find.byKey(const ValueKey('saveHost')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('saveHost')));
    for (var i = 0; i < 1000 && find.byKey(const ValueKey('closePanel')).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byKey(const ValueKey('closePanel')), findsNothing, reason: 'saved and closed');
    expect(find.text('Home NAS'), findsOneWidget);

    // Group settings open in the same place.
    await tester.tap(find.byKey(const ValueKey('groupSettings-Production')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('groupUsername')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('closePanel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('groupUsername')), findsNothing);

    // Quick connect is a dialog, not a page.
    await tester.tap(find.byKey(const ValueKey('quickConnect')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byKey(const ValueKey('host')), findsOneWidget);
  });
}
