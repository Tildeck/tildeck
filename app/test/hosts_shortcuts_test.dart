import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/vault/groups.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';

ConnectionLogEntry connection(
  int minute,
  String label, {
  String? hostId,
  ConnectionProtocol? protocol,
  String? agentId,
}) => ConnectionLogEntry(
  id: 'log-$minute',
  label: label,
  hostId: hostId,
  protocol: protocol ?? ConnectionProtocol.ssh,
  startedAt: DateTime.utc(2026, 7, 1, 10, minute),
  agentId: agentId,
);

void main() {
  List<VaultEntry> tree() => [
    const GroupEntry(id: 'office', name: 'Office'),
    sampleHost('web', group: 'Office/Web'),
    sampleHost('db', group: 'Office/Db'),
    sampleHost('home', group: 'Home'),
  ];

  testWidgets('a folded group is still folded when the page opens again', (tester) async {
    final vault = await tester.vaultWith(tree());
    await tester.showHosts(vault);
    await tester.tapKey('folderToggle-Office/Web');
    expect(byKey('host-web'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.showHosts(vault);
    expect(byKey('host-web'), findsNothing);
    expect(byKey('host-db'), findsOneWidget);

    await tester.tapKey('folderToggle-Office/Web');
    expect(byKey('host-web'), findsOneWidget);
    expect(foldedGroups(vault), isEmpty);
  });

  for (final desktop in [false, true]) {
    testWidgets('a press anywhere on the row of a group folds it, ${desktop ? 'on a computer' : 'on a phone'}', (
      tester,
    ) async {
      final vault = await tester.vaultWith(tree());
      await tester.showHosts(vault, desktop: desktop);
      await tester.tap(find.text('Web'));
      await tester.pumpAndSettle();
      expect(byKey('host-web'), findsNothing);
      expect(byKey('host-db'), findsOneWidget);
      final empty = desktop
          ? tester.getRect(byKey('groupMenu-Office/Web')).centerRight + const Offset(80, 0)
          : tester.getRect(byKey('openFolder-Office/Web')).centerLeft - const Offset(16, 0);
      await tester.tapAt(empty);
      await tester.pumpAndSettle();
      expect(byKey('host-web'), findsOneWidget);
      await tester.tap(byKey('groupMenu-Office/Web'));
      await tester.pumpAndSettle();
      expect(byKey('groupRename'), findsOneWidget);
      expect(byKey('host-web'), findsOneWidget, reason: 'the buttons of the row do not fold it');
    });
  }

  test('folding follows a group that is renamed, moved, or taken apart, also when that is undone', () async {
    final vault = await newVault(tree());
    await foldGroup(vault, 'Office', folded: true);
    await foldGroup(vault, 'Office/Web', folded: true);
    await foldGroup(vault, 'Home', folded: true);

    final undoMove = await moveGroup(vault, 'Office', 'Work/Office');
    expect(foldedGroups(vault), ['Work/Office', 'Work/Office/Web', 'Home']);
    await undoMove();
    expect(foldedGroups(vault), ['Office', 'Office/Web', 'Home']);

    await deleteGroupKeepingHosts(vault, 'Office');
    expect(foldedGroups(vault), ['Web', 'Home']);

    await vault.delete('home');
    await foldGroup(vault, 'Db', folded: true);
    expect(foldedGroups(vault), ['Web', 'Db'], reason: 'groups that are gone are forgotten');
  });

  testWidgets('the last ten connections are shown, each once, with the servers that are not saved', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('web'),
      sampleHost('switch').copyWith(protocol: ConnectionProtocol.telnet, port: 23),
      connection(52, 'root@10.0.0.9', agentId: 'agent'),
      connection(51, 'root@behind.example.com', agentId: 'agent'),
      connection(50, 'root@10.0.0.9'),
      connection(49, 'root@10.0.0.9'),
      connection(48, 'ops@web.example.com', hostId: 'web'),
      connection(47, 'ops@web.example.com'),
      connection(46, '10.0.0.5:2323', protocol: ConnectionProtocol.telnet),
      connection(45, 'COM3', protocol: ConnectionProtocol.serial),
      connection(44, 'ops@gone.example.com', hostId: 'gone'),
      for (var i = 1; i < 20; i++) connection(40 - i, 'ops@old-$i.example.com'),
    ]);
    final opened = await tester.showHosts(vault);
    final chips = tester.widgetList<InputChip>(
      find.byWidgetPredicate((w) => w is InputChip && w.key.toString().contains('recent-')),
    );
    expect(
      [for (final chip in chips) (chip.label as Text).data],
      [
        'root@10.0.0.9',
        'web',
        '10.0.0.5:2323',
        'ops@gone.example.com',
        for (var i = 1; i < 7; i++) 'ops@old-$i.example.com',
      ],
    );

    await tester.tap(find.text('10.0.0.5:2323'));
    await tester.pumpAndSettle();
    final target = opened.single;
    expect(
      (target.protocol, target.host, target.port, target.hostId),
      (ConnectionProtocol.telnet, '10.0.0.5', 2323, null),
    );
  });

  testWidgets('recent connections are marked with Ctrl and opened side by side, saved or not', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('web'),
      sampleHost('db'),
      connection(50, 'root@10.0.0.9'),
      connection(49, 'ops@web.example.com', hostId: 'web'),
    ]);
    tester.window(desktopWindow);
    final sideBySide = <List<String>>[];
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: HostsPage(
            vault: vault,
            desktop: true,
            onConnect: (_) => fail('marking does not connect'),
            onConnectAll: (_) {},
            onOpenSideBySide: (hosts) async {
              sideBySide.add([for (final place in hosts) place.host.host]);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'recent-web');
    expect(byKey('moveSelected'), findsOneWidget);
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'recent-unsaved:ssh:root@10.0.0.9');
    expect(byKey('moveSelected'), findsNothing, reason: 'an unsaved server has no group');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.saved();
    expect(vault.entry<HostEntry>('web'), isNotNull);
    await tester.tap(byKey('openSideBySide'));
    await tester.pumpAndSettle();
    expect(sideBySide, [
      ['web.example.com', '10.0.0.9'],
    ]);
  });
}
