import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/grouped_list.dart';
import 'package:tildeck/vault/models.dart';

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
    LookShape shape() => tester.element(shell.key('host-web')).shape;
    expect(shape().phone, isTrue);
    expect(find.byType(GroupedRow), findsWidgets);

    await shell.resize(_tablet);
    expect(shape().phone, isFalse);
    expect(find.byType(GroupedRow), findsNothing);
  });

  testWidgets('a computer never has the phone look', (tester) async {
    final shell = await Shell.start(tester, size: _phone, hosts: [_server]);
    expect(tester.element(shell.key('host-web')).shape.phone, isFalse);
  }, variant: TargetPlatformVariant.desktop());
}
