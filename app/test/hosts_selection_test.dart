import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/ui/proxy_editor.dart';
import 'package:tildeck/ui/snippet_editor.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  List<VaultEntry> hosts() => [
    sampleHost('a', group: 'Lab'),
    sampleHost('b', group: 'Lab', tags: ['old']),
    sampleHost('c'),
    sampleHost('d'),
    const GroupEntry(id: 'g', name: 'Office'),
    KeyEntry(id: 'k', name: 'Laptop', privateKey: testSecret()),
  ];

  Set<String> selected(WidgetTester tester) => {
    for (final id in ['a', 'b', 'c', 'd'])
      if (byKey('selected-$id').evaluate().isNotEmpty) id,
  };

  Map<String, String> groups(PersonalVault vault) => {for (final h in vault.hosts) h.id: h.group};

  testWidgets('Ctrl, Shift and Ctrl+A select hosts, and Escape lets go', (tester) async {
    final vault = await tester.vaultWith(hosts());
    final together = <HostEntry>[];
    final opened = await tester.showHosts(
      vault,
      onConnectAll: (places) => together.addAll(places.map((place) => place.host)),
    );
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-a');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
    expect(selected(tester), {'a', 'c'});
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
    expect(selected(tester), {'a'});
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-a');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-b');
    await tester.tapHolding(LogicalKeyboardKey.shiftLeft, 'host-d');
    expect(selected(tester), {'b', 'c', 'd'});
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(selected(tester), isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(selected(tester), {'b', 'c', 'd'});
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(selected(tester), {'a', 'b', 'c', 'd'});
    expect(opened, isEmpty, reason: 'selecting never connects');
    await tester.tapKey('connectSelected');
    expect(together.map((host) => host.id), unorderedEquals(['a', 'b', 'c', 'd']));
  });

  testWidgets('Alt+Z brings back the last selection of several, also after a click on one host', (tester) async {
    final vault = await tester.vaultWith([...hosts(), const PreferencesEntry(connectOnDoubleClick: true)]);
    await tester.showHosts(vault);
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-a');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
    await tester.tapKey('host-b');
    expect(selected(tester), {'b'});
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(selected(tester), {'a', 'c'});
  });

  testWidgets('on the phone a long press starts selecting and taps add to it', (tester) async {
    final vault = await tester.vaultWith(hosts());
    final opened = await tester.showHosts(vault, desktop: false);
    await tester.longPress(byKey('host-a'));
    await tester.pumpAndSettle();
    await tester.tapKey('host-c');
    expect(selected(tester), {'a', 'c'});
    expect(opened, isEmpty);
    await tester.tapKey('clearSelection');
    await tester.tapKey('host-c');
    expect(opened.single.hostId, 'c');
  });

  testWidgets('several hosts are moved, tagged, and given a key together, each with an undo', (tester) async {
    final vault = await tester.vaultWith(hosts());
    await tester.showHosts(vault);
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-b');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');

    await tester.tapKey('moveSelected');
    await tester.type('groupSearch', 'off');
    await tester.tapKey('pickGroup-Office');
    expect(groups(vault), {'a': 'Lab', 'b': 'Office', 'c': 'Office', 'd': ''});
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(groups(vault), {'a': 'Lab', 'b': 'Lab', 'c': '', 'd': ''});

    await tester.tapKey('tagSelected');
    await tester.type('hostTags', 'nginx, eu');
    await tester.tapKey('confirmTags');
    expect(vault.entry<HostEntry>('b')!.tags, ['old', 'nginx', 'eu']);
    expect(vault.entry<HostEntry>('c')!.tags, ['nginx', 'eu']);

    await tester.tapKey('signInSelected');
    await tester.tapKey('signInWith-k');
    for (final id in ['b', 'c']) {
      final host = vault.entry<HostEntry>(id)!;
      expect((host.auth, host.keyId), (HostAuth.key, 'k'));
    }
    expect(vault.entry<HostEntry>('d')!.keyId, isNull);
  });

  testWidgets('several hosts are duplicated and deleted, and the deletion can be undone', (tester) async {
    final vault = await tester.vaultWith(hosts());
    await tester.showHosts(vault);
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-d');
    await tester.tapKey('duplicateSelected');
    expect(vault.hosts.map((h) => h.name), containsAll(['c (copy)', 'd (copy)']));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.saved();
    expect(vault.hosts.map((h) => h.name), ['a', 'b', 'c', 'd'], reason: 'the copies were the ones selected');
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(vault.hosts, hasLength(6));
  });

  testWidgets('a jump host is deleted only after naming the hosts that use it', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('jump'),
      sampleHost('web', name: 'Web server').copyWith(jumpHostIds: ['jump']),
    ]);
    await tester.showHosts(vault);
    Future<void> delete() async {
      await tester.tapKey('hostMenu-jump');
      await tester.tapKey('hostDelete');
    }

    await delete();
    expect(
      find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('Web server', findRichText: true)),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.saved();
    expect(vault.hosts, hasLength(2));
    await delete();
    await tester.tapKey('deleteUsed');
    expect(vault.hosts.map((h) => h.id), ['web']);
  });

  testWidgets('what arrives while a dialog about hosts is open is kept, also by the undo', (tester) async {
    final vault = await tester.vaultWith([
      ...hosts(),
      sampleHost('web').copyWith(jumpHostIds: ['b']),
    ]);
    await tester.showHosts(vault);
    Future<void> arrives(Map<String, Object?> change, {List<String> deleting = const []}) async {
      final b = vault.entry<HostEntry>('b')!;
      await tester.runAsync(
        () => vault.putAll([
          HostEntry.fromJson('b', {...b.dataJson(), ...change}),
        ], deleting: deleting),
      );
      await tester.pumpAndSettle();
    }

    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-b');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
    await tester.tapKey('moveSelected');
    await arrives({'notes': 'rack 4'}, deleting: ['c']);
    await tester.tapKey('pickGroup-Office');
    HostEntry b() => vault.entry<HostEntry>('b')!;
    expect((b().group, b().notes, vault.entry<HostEntry>('c')), ('Office', 'rack 4', null));

    await tester.tapKey('hostMenu-b');
    await tester.tapKey('hostDelete');
    await arrives({'notes': 'rack 5'});
    await tester.tapKey('deleteUsed');
    expect(vault.entry<HostEntry>('b'), isNull);
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(b().notes, 'rack 5');
  });

  for (final (entry, open, field, save, elsewhere) in [
    (
      const SnippetEntry(id: 'e', name: 'Before', command: 'uptime'),
      (BuildContext context, PersonalVault vault) => showSnippetEditor(context, vault, snippet: vault.entry('e')),
      'snippetName',
      'saveSnippet',
      {
        'targets': ['a'],
      },
    ),
    (
      const IdentityEntry(id: 'e', name: 'Before', username: 'ops'),
      (BuildContext context, PersonalVault vault) => showIdentityEditor(context, vault, identity: vault.entry('e')),
      'identityName',
      'saveIdentity',
      {'username': 'deploy'},
    ),
    (
      const ProxyEntry(id: 'e', name: 'Before', host: 'proxy.test', port: 1080),
      (BuildContext context, PersonalVault vault) => showProxyEditor(context, vault, proxy: vault.entry('e')),
      'proxyName',
      'saveProxy',
      {'port': 3128},
    ),
    (
      const PortForwardEntry(id: 'e', name: 'Before', hostId: 'a', bindPort: 8080, destHost: 'db.test', destPort: 5432),
      (BuildContext context, PersonalVault vault) =>
          showForwardEditor(context, vault, DeviceSettingsStore(), rule: vault.entry('e')),
      'forwardName',
      'saveForward',
      {'dest_port': 5433},
    ),
  ]) {
    testWidgets('saving a ${entry.type} keeps what arrived while its editor was open', (tester) async {
      final vault = await tester.vaultWith([...hosts(), entry]);
      tester.window(desktopWindow);
      await tester.pumpWidget(localized(const Scaffold()));
      open(tester.element(find.byType(Scaffold)), vault).ignore();
      await tester.pumpAndSettle();
      final change = {...entry.dataJson(), ...elsewhere};
      await tester.runAsync(() => vault.put(VaultEntry.fromJson('e', entry.type, change)));
      await tester.type(field, 'After');
      await tester.tapKey(save);
      expect(vault.entry<VaultEntry>('e')!.dataJson(), {...change, 'name': 'After'});
    });
  }

  testWidgets('dragging a selected host onto a group moves the whole selection', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final vault = await tester.vaultWith(hosts());
      await tester.showHosts(vault);
      await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
      await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-d');
      final drag = await tester.startGesture(tester.getCenter(byKey('host-c')), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await drag.moveBy(const Offset(10, -10));
      await tester.pump();
      expect(find.text('2 hosts'), findsOneWidget, reason: 'what is being dragged');
      await drag.moveTo(tester.getCenter(byKey('group-Office')));
      await tester.pump();
      await tester.pump();
      await drag.up();
      await tester.saved();
      expect(groups(vault), {'a': 'Lab', 'b': 'Lab', 'c': 'Office', 'd': 'Office'});
      expect(selected(tester), isEmpty);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the order and the grid or list are remembered in the vault', (tester) async {
    final day = DateTime.utc(2026, 1, 1);
    final vault = await tester.vaultWith([
      sampleHost('a').copyWith(createdAt: day),
      sampleHost('b').copyWith(createdAt: day.add(const Duration(days: 2))),
      sampleHost('c').copyWith(createdAt: day.add(const Duration(days: 1))),
      ConnectionLogEntry(id: 'h', hostId: 'c', label: 'c', startedAt: day, endedAt: day),
    ]);
    await tester.showHosts(vault);
    List<String> order() {
      final cards = {
        for (final id in ['a', 'b', 'c']) id: tester.getTopLeft(byKey('host-$id')),
      };
      return cards.keys.toList()..sort((x, y) {
        final (p, q) = (cards[x]!, cards[y]!);
        return p.dy == q.dy ? p.dx.compareTo(q.dx) : p.dy.compareTo(q.dy);
      });
    }

    expect(order(), ['a', 'b', 'c']);
    await tester.tapKey('sortHosts');
    await tester.tapKey('sort-added');
    expect(order(), ['b', 'c', 'a']);
    await tester.tapKey('sortHosts');
    await tester.tapKey('sort-lastUsed');
    expect(order(), ['c', 'a', 'b']);
    expect(tester.getTopLeft(byKey('host-c')).dy, tester.getTopLeft(byKey('host-a')).dy, reason: 'a grid');
    await tester.tapKey('hostsView');
    expect(tester.getTopLeft(byKey('host-c')).dy, lessThan(tester.getTopLeft(byKey('host-a')).dy), reason: 'a list');

    await tester.pumpWidget(const SizedBox());
    await tester.showHosts(vault);
    expect(order(), ['c', 'a', 'b']);
    expect((vault.preferences.hostSort, vault.preferences.hostsAsList), (HostSort.lastUsed, true));
  });
}
