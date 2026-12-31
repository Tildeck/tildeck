import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/keys_page.dart';
import 'package:tildeck/ui/known_hosts_page.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'golden_test.dart' show loadFonts;
import 'hosts_support.dart';
import 'own_vault_support.dart';
import 'test_secrets.dart';

void main() {
  setUpAll(loadFonts);

  Future<void> show(WidgetTester tester, Widget page, {Size size = desktopWindow}) async {
    tester.window(size);
    await tester.pumpWidget(localized(page));
    await tester.pumpAndSettle();
  }

  int marked(WidgetTester tester) => byKey('selectedItem').evaluate().length;

  testWidgets('several keys are deleted together, after saying who uses them, and one undo brings them back', (
    tester,
  ) async {
    final vault = await tester.vaultWith([
      for (final name in ['Laptop', 'Server', 'Old']) KeyEntry(id: name, name: name, privateKey: testSecret()),
      for (final name in ['web', 'db'])
        HostEntry(id: name, name: name, host: name, username: 'ops', auth: HostAuth.key, keyId: 'Laptop'),
    ]);
    await show(tester, KeysPage(vault: vault));
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'openKey-Laptop');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'openKey-Server');
    expect(find.text('2 selected'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(find.textContaining('(2)', findRichText: true), findsOneWidget, reason: 'how many hosts use them');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(vault.keys, hasLength(3));
    await tester.tapKey('deleteSelected');
    await tester.tapKey('deleteUsed');
    expect(vault.keys.map((key) => key.name), ['Old']);
    expect(byKey('selectionBar'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(vault.keys, hasLength(3));
  });

  testWidgets('Ctrl+A selects the identities, and Escape lets go before anything opens', (tester) async {
    final vault = await tester.vaultWith([
      for (final name in ['admin', 'deploy', 'ops']) IdentityEntry(id: name, name: name, username: name),
    ]);
    await show(tester, IdentitiesPage(vault: vault));
    await tester.selectAllWithKeys();
    expect(marked(tester), 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(marked(tester), 0);
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'identity-admin');
    await tester.tapHolding(LogicalKeyboardKey.shiftLeft, 'identity-deploy');
    await tester.tapKey('deleteSelected');
    expect(vault.identities.map((identity) => identity.name), ['ops']);
  });

  testWidgets('selected rules are started, stopped and deleted together', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('web'),
      for (final (i, name) in ['a', 'b', 'c'].indexed)
        PortForwardEntry(id: name, name: name, hostId: 'web', bindPort: 9000 + i, destHost: 'db', destPort: 1),
    ]);
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    final asked = <String>[];
    await show(
      tester,
      PortForwardsPage(
        vault: vault,
        settings: DeviceSettingsStore(),
        manager: manager,
        connect: (_, place) => ({required attended}) async {
          asked.add(place.host.id);
          throw const ConnectException(ConnectProblem.disconnected);
        },
      ),
    );
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'forwardStatus-a');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'forwardStatus-b');
    expect(byKey('stopSelected'), findsNothing, reason: 'none runs');
    await tester.tapKey('startSelected');
    expect(asked, ['web', 'web']);
    expect(
      (manager.problemOf('a') != null, manager.problemOf('b') != null, manager.problemOf('c')),
      (true, true, null),
    );

    final waiting = Completer<SSHClient>();
    for (final rule in vault.forwards.take(2)) {
      unawaited(manager.start(ownRule(rule, ({required attended}) => waiting.future)));
    }
    await tester.pumpAndSettle();
    await tester.selectAllWithKeys();
    await tester.tapKey('stopSelected');
    expect(manager.running, 0);

    unawaited(manager.start(ownRule(vault.forwards.first, ({required attended}) => waiting.future)));
    await tester.selectAllWithKeys();
    await tester.tapKey('deleteSelected');
    expect((vault.forwards.length, manager.running), (0, 0), reason: 'a deleted rule does not go on running');
    expect(find.text('3 rules deleted'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(vault.forwards, hasLength(3));
  });

  testWidgets('a running rule restarts when its editor closes only if it connects otherwise', (tester) async {
    const rule = PortForwardEntry(id: 'r', name: 'Db', hostId: 'web', bindPort: 9000, destHost: 'db', destPort: 1);
    final vault = await tester.vaultWith([sampleHost('web'), rule]);
    final manager = ForwardManager();
    addTearDown(manager.dispose);
    var starts = 0;
    Future<SSHClient> connect({required bool attended}) {
      starts++;
      return Completer<SSHClient>().future;
    }

    await show(
      tester,
      PortForwardsPage(vault: vault, settings: DeviceSettingsStore(), manager: manager, connect: (_, _) => connect),
    );
    await tester.tapKey('forwardSwitch-Db');
    for (final (field, text, expected) in [('forwardName', 'Database', 1), ('forwardBindPort', '9001', 2)]) {
      await tester.tap(find.byKey(ValueKey('forwardMenu-${vault.forwards.single.name}')));
      await tester.pumpAndSettle();
      await tester.tapKey('editForward');
      await tester.type(field, text);
      await tester.tapKey('saveForward');
      expect(starts, expected, reason: field);
    }
    expect(manager.isOn('r'), isTrue);
  });

  testWidgets('trusted server keys are selected with a long press on the phone and forgotten together', (tester) async {
    final vault = await tester.vaultWith([
      for (final host in ['a.test', 'b.test', 'c.test'])
        KnownHostEntry(id: host, host: host, port: 22, keyType: 'ssh-ed25519', fingerprint: 'SHA256:$host'),
    ]);
    await show(tester, KnownHostsPage(vault: vault), size: phoneScreen);
    await tester.longPress(find.text('a.test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('c.test'));
    await tester.pumpAndSettle();
    await tester.tapKey('deleteSelected');
    expect(vault.knownHosts.map((entry) => entry.host), ['b.test']);
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(vault.knownHosts, hasLength(3));
  });

  group('with a mouse', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);

    Future<void> onWindows(Future<void> Function() body) async {
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    testWidgets('the selected snippets are dragged into a folder, and out of all folders', (tester) async {
      await onWindows(() async {
        final vault = await tester.vaultWith([
          const SnippetEntry(id: 'a', name: 'Restart', command: 'restart', folder: 'Nginx'),
          const SnippetEntry(id: 'b', name: 'Uptime', command: 'uptime'),
          const SnippetEntry(id: 'c', name: 'Disk', command: 'df'),
        ]);
        await show(tester, SnippetsPage(vault: vault));
        await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'snippet-Uptime');
        await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'snippet-Disk');
        await tester.dragWithMouse('snippet-Disk', 'snippetFolder-Nginx');
        expect(vault.snippets.map((snippet) => snippet.folder), everyElement('Nginx'));
        await tester.tap(find.text('Undo'));
        await tester.saved();
        expect(vault.entry<SnippetEntry>('c')!.folder, '');
        final drag = await tester.startGesture(
          tester.getCenter(byKey('snippet-Restart')),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveBy(const Offset(10, 10));
        await tester.pump();
        await tester.pump();
        await drag.moveTo(tester.getCenter(byKey('snippetFolder-')));
        await tester.pump();
        await drag.up();
        await tester.saved();
        expect(vault.entry<SnippetEntry>('a')!.folder, '');
      });
    });

    testWidgets('a group is dragged into another, never into itself, and the move can be undone', (tester) async {
      await onWindows(() async {
        final vault = await tester.vaultWith([
          sampleHost('web', group: 'Lab/Web'),
          const GroupEntry(id: 'g', name: 'Office'),
        ]);
        await tester.showHosts(vault);
        await tester.dragWithMouse('group-Lab', 'group-Lab/Web');
        expect(vault.hosts.single.group, 'Lab/Web');
        await tester.dragWithMouse('group-Lab', 'group-Office');
        expect(vault.hosts.single.group, 'Office/Lab/Web');
        await tester.tap(find.text('Undo'));
        await tester.saved();
        expect(vault.hosts.single.group, 'Lab/Web');
      });
    });
  });

  testWidgets('a right click on a group opens its menu', (tester) async {
    final vault = await tester.vaultWith([sampleHost('a', group: 'Lab'), sampleHost('b', group: 'Lab')]);
    final opened = <HostPlace>[];
    await tester.showHosts(vault, onConnectAll: opened.addAll);
    await tester.tap(byKey('group-Lab'), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(byKey('groupRename'), findsOneWidget);
    await tester.tapKey('groupOpenAll');
    expect(opened.map((place) => place.host.id), ['a', 'b']);
  });

  testWidgets('with the setting on, one click selects a host and a double click connects', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('a'),
      sampleHost('b'),
      const PreferencesEntry(connectOnDoubleClick: true),
    ]);
    final opened = await tester.showHosts(vault);
    await tester.tapKey('host-a');
    await tester.pump(const Duration(seconds: 1));
    await tester.tapKey('host-b');
    await tester.pump(const Duration(seconds: 1));
    expect((opened.length, byKey('selected-a').evaluate().length, byKey('selected-b').evaluate().length), (0, 0, 1));
    await tester.tap(byKey('host-a'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(byKey('host-a'));
    await tester.pumpAndSettle();
    expect(opened.single.hostId, 'a');
  });

  testWidgets('with that setting, Enter on a host connects to it, and Delete after a click deletes it', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('a'),
      sampleHost('b'),
      const PreferencesEntry(connectOnDoubleClick: true),
    ]);
    final opened = await tester.showHosts(vault);
    Focus.of(tester.element(find.descendant(of: byKey('host-b'), matching: find.byType(Text)).first)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened.map((target) => target.hostId), ['b']);
    await tester.type('hostSearch', 'a');
    await tester.tapKey('host-a');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.saved();
    expect(vault.hosts.map((host) => host.id), ['b']);
  });

  testWidgets('several selected hosts are opened side by side', (tester) async {
    final vault = await tester.vaultWith([sampleHost('a'), sampleHost('b'), sampleHost('c')]);
    final beside = <List<String>>[];
    await show(
      tester,
      Scaffold(
        body: HostsPage(
          vault: vault,
          desktop: true,
          onConnect: (_) {},
          onOpenSideBySide: (hosts) async {
            beside.add([for (final place in hosts) place.host.id]);
            return true;
          },
        ),
      ),
    );
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-a');
    expect(byKey('openSideBySide'), findsNothing, reason: 'one host has nothing beside it');
    await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'host-c');
    await tester.tapKey('openSideBySide');
    expect(beside, [
      ['a', 'c'],
    ]);
    expect(byKey('selectionBar'), findsNothing);
  });

  test('the double click setting is kept with the other preferences', () {
    const on = PreferencesEntry(connectOnDoubleClick: true);
    expect(PreferencesEntry.fromJson('', on.dataJson()).connectOnDoubleClick, isTrue);
    expect(PreferencesEntry.fromJson('', const {}).connectOnDoubleClick, isNull);
  });
}
