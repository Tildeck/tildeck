import 'dart:async';

import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/terminal/terminal_themes.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/grouped_list.dart';
import 'package:tildeck/ui/phone_look.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/ui/terminal_colors.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';
import 'shell_harness.dart';

const _phone = Size(360, 740);
const _tablet = Size(1000, 800);

const _server = HostEntry(id: 'web', name: 'Web', group: 'Home', host: 'web.test', username: 'deploy');

Set<Object?> _entries(WidgetTester tester) => {
  for (final entry in tester.widgetList<PopupMenuItem<dynamic>>(
    find.byWidgetPredicate((widget) => widget is PopupMenuItem),
  ))
    (entry.key, entry.enabled),
};

void main() {
  testWidgets('a menu offers the same actions in the sheet of a phone and in the popup of a tablet', (tester) async {
    final shell = await Shell.start(tester, size: _phone, hosts: [_server]);
    for (final menu in ['hostMenu-web', 'groupMenu-Home']) {
      await shell.resize(_phone);
      await shell.tap(menu);
      expect(find.byType(BottomSheet), findsOneWidget, reason: menu);
      final inSheet = _entries(tester);
      await shell.back();
      expect(find.byType(BottomSheet), findsNothing, reason: menu);

      await shell.resize(_tablet);
      await shell.tap(menu);
      expect(find.byType(BottomSheet), findsNothing, reason: menu);
      expect(inSheet, _entries(tester), reason: menu);
      expect(inSheet.length, greaterThan(3), reason: menu);
      await shell.back();
    }
  });

  testWidgets('an action of the sheet runs, also the last one of a long menu on a low screen', (tester) async {
    final shell = await Shell.start(tester, size: const Size(740, 360), hosts: [_server]);
    await shell.tap('hostMenu-web');
    await shell.tap('hostDelete');
    expect(find.byType(BottomSheet), findsNothing);
    expect(shell.vault.hosts, isEmpty);
  });

  testWidgets('an action chosen after the phone was unfolded with its menu open still runs', (tester) async {
    const rule = PortForwardEntry(id: 'r', name: 'Db', hostId: 'web', bindPort: 9000, destHost: 'db', destPort: 1);
    final vault = await tester.vaultWith([_server, rule]);
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    tester.window(_phone);
    await tester.pumpWidget(
      localized(
        PhoneLook(
          child: PortForwardsPage(
            vault: vault,
            settings: DeviceSettingsStore(),
            manager: manager,
            connect: (_, _) =>
                ({required attended}) => Completer<SSHClient>().future,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(byKey('forwardMenu-Db'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    tester.window(_tablet);
    await tester.pumpAndSettle();
    await tester.tap(byKey('selectItem'));
    await tester.pumpAndSettle();
    expect(byKey('deleteSelected'), findsOneWidget);
  });

  testWidgets('the hosts have as much room on a low screen as under the bar with the logo', (tester) async {
    await Shell.start(tester, size: const Size(740, 360), hosts: [_server]);
    expect(tester.getSize(find.byType(ListView)).height, greaterThanOrEqualTo(168));
  });

  testWidgets('the found hosts stay in view while the keyboard is open', (tester) async {
    await Shell.start(tester, size: _phone, hosts: [_server]);
    tester.view.viewInsets = const FakeViewPadding(bottom: 290);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(ListView)).height, greaterThan(250));
  });

  testWidgets('a session offers its menu in a sheet after a long press', (tester) async {
    final shell = await Shell.start(tester, size: _phone);
    await shell.tap('host-alpha');
    await shell.tap('sessionBack');
    await shell.tap('placeConnections');
    await tester.longPress(shell.key('connection-0'));
    await shell.settle();
    expect(find.descendant(of: find.byType(BottomSheet), matching: shell.key('tabRename')), findsOneWidget);
  });

  testWidgets('only a phone has the phone look, also after the screen changes its size', (tester) async {
    final shell = await Shell.start(tester, size: _phone, hosts: [_server]);
    BuildContext host() => tester.element(shell.key('host-web'));
    expect(host().shape.phone, isTrue);
    expect(GroupedRow.holds(host()), isTrue);

    await shell.resize(_tablet);
    expect(host().shape.phone, isFalse);
    expect(GroupedRow.holds(host()), isFalse);
  });

  testWidgets('on a phone the text over the colours of any terminal is readable', (tester) async {
    double contrast(Color a, Color b) {
      final (one, other) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
      return one > other ? one / other : other / one;
    }

    for (final named in terminalThemes) {
      final c = colorsOfTerminal(named.theme, phone: true);
      final field = Color.alphaBlend(c.fill, c.page);
      expect(contrast(c.ink, field), greaterThan(4.5), reason: named.id);
      expect(contrast(c.muted, c.page), greaterThan(4.5), reason: named.id);
    }
  });

  testWidgets('a computer never has the phone look', (tester) async {
    final shell = await Shell.start(tester, size: _phone, hosts: [_server]);
    expect(tester.element(shell.key('host-web')).shape.phone, isFalse);
  }, variant: TargetPlatformVariant.desktop());
}
