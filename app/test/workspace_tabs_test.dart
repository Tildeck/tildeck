import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart' show TerminalView;

import 'golden_test.dart' show loadFonts;
import 'android_keyboard.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';

const _names = ['alpha', 'beta', 'delta', 'gamma'];

void main() {
  setUpAll(loadFonts);

  Future<void> open(Shell shell, List<String> hosts) async {
    for (final host in hosts) {
      if (shell.shows('sessionBack')) await shell.tap('sessionBack');
      await shell.tap(shell.shows('nav-hosts') ? 'nav-hosts' : 'placeHosts');
      await shell.tap('host-$host');
    }
  }

  Future<Shell> start(
    WidgetTester tester, {
    List<String> opening = const [],
    Size size = const Size(1600, 900),
    bool keyBar = false,
  }) async {
    final shell = await Shell.start(
      tester,
      size: size,
      keyBar: keyBar,
      hosts: [for (final name in _names) telnetHost(name)],
    );
    await open(shell, opening);
    return shell;
  }

  List<String> strip(WidgetTester tester) => [
    for (var i = 0; find.byKey(ValueKey('tab-$i')).evaluate().isNotEmpty; i++)
      tester
          .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('tab-$i')), matching: find.byType(Text)))
          .first
          .data!,
  ];

  TerminalSession sessionOf(WidgetTester tester, String host) => tester
      .widgetList<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false))
      .map((panel) => panel.session)
      .firstWhere((session) => session.target.host == '$host.test');

  Rect? paneOf(WidgetTester tester, String host) {
    final view = find.byWidgetPredicate((w) => w is TerminalView && w.terminal == sessionOf(tester, host).terminal);
    final pane = find.ancestor(
      of: view,
      matching: find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key! as ValueKey).value}'.startsWith('pane-')),
    );
    return pane.evaluate().isEmpty ? null : tester.getRect(pane.first);
  }

  List<String> panes(WidgetTester tester) => [
    for (final name in _names)
      if (find
              .byWidgetPredicate((w) => w is TerminalPanel && w.session.target.host == '$name.test')
              .evaluate()
              .isNotEmpty &&
          paneOf(tester, name) != null)
        name,
  ];

  Future<void> drag(Shell shell, String from, Offset to) async {
    final tester = shell.tester;
    final gesture = await tester.startGesture(tester.getCenter(shell.key(from)), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveTo(to);
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.up();
    await shell.settle();
  }

  Offset side(Rect box, Alignment alignment) => alignment
      .withinRect(box.deflate(box.shortestSide * 0.12))
      .translate(0, alignment == Alignment.topCenter ? 20 : 0);

  Rect content(Shell shell) => shell.tester.getRect(shell.key('content'));

  Future<void> type(Shell shell, String text) async {
    await typeWithKeyboard(shell.tester, text);
    await shell.settle();
  }

  Map<String, String> typed(Shell shell) => {
    for (final MapEntry(:key, :value) in shell.connector.opened.entries) key.split('.').first: value.last.typed,
  };

  Future<void> menu(Shell shell, String target, String action) async {
    await shell.tester.tap(shell.key(target), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap(action);
  }

  group('workspaces', () {
    testWidgets('several exist at once, and each keeps its own panes and their sizes', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      await shell.tap('splitView');
      expect(strip(tester), ['beta, alpha']);
      await open(shell, ['gamma', 'delta']);
      await shell.tap('tab-1');
      expect(panes(tester), isEmpty, reason: 'a terminal outside a workspace is shown alone');

      await drag(shell, 'tabDrag-2', side(content(shell), Alignment.centerRight));
      expect(strip(tester), ['beta, alpha', 'gamma, delta']);
      expect(panes(tester), ['delta', 'gamma']);

      final even = paneOf(tester, 'gamma')!.width;
      await tester.drag(shell.key('divider-0'), const Offset(200, 0));
      await shell.settle();
      expect(paneOf(tester, 'gamma')!.width, closeTo(even + 200, 2));
      await shell.tap('tab-0');
      expect(panes(tester), ['alpha', 'beta']);
      expect(paneOf(tester, 'alpha')!.width, closeTo(even, 2));
      await shell.tap('nav-hosts');
      await shell.tap('tab-1');
      expect(paneOf(tester, 'gamma')!.width, closeTo(even + 200, 2));

      await tester.tap(shell.key('divider-0'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(shell.key('divider-0'));
      await shell.settle();
      expect(paneOf(tester, 'gamma')!.width, closeTo(even, 2));
      await tester.drag(shell.key('divider-0'), const Offset(3000, 0));
      await shell.settle();
      expect(paneOf(tester, 'delta')!.width, closeTo(240, 2), reason: 'the smallest a pane is dragged to');
    });

    testWidgets('a tab dropped on a side of a pane splits it there', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma', 'delta']);
      await shell.tap('tab-0');
      await drag(shell, 'tabDrag-1', side(content(shell), Alignment.bottomCenter));
      Rect of(String host) => paneOf(tester, host)!;
      expect(of('beta').top, greaterThan(of('alpha').bottom - 1));
      expect(of('beta').width, of('alpha').width);

      await drag(shell, 'tabDrag-1', side(of('beta'), Alignment.centerLeft));
      expect(of('gamma').right, lessThan(of('beta').left + 1));
      expect(of('gamma').top, of('beta').top);

      await drag(shell, 'tabDrag-1', side(of('alpha'), Alignment.topCenter));
      expect(of('delta').bottom, lessThan(of('alpha').top + 1));
      expect(of('delta').width, of('alpha').width);
      expect(strip(tester), hasLength(1));

      await drag(shell, 'paneHandle-3', side(of('delta'), Alignment.centerRight));
      expect(of('beta').left, greaterThan(of('delta').right - 1), reason: 'a pane is moved the same way');
      expect(of('beta').top, of('delta').top);
      expect(shell.connector.opened.values.map((c) => c.length), everyElement(1));
    });

    testWidgets('a right-to-left screen splits on the side the tab was dropped on', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      shell.settings.update(shell.settings.value.copyWith(locale: () => const Locale('he'))).ignore();
      await shell.settle();
      await drag(shell, 'tabDrag-0', side(content(shell), Alignment.centerLeft));
      expect(paneOf(tester, 'alpha')!.right, lessThan(paneOf(tester, 'beta')!.left + 1));
    });

    testWidgets('a pane is taken out to its own tab, dragged out, or closed', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma', 'delta']);
      for (final to in [Alignment.centerRight, Alignment.bottomCenter, Alignment.bottomCenter]) {
        await shell.tap('tab-0');
        await drag(shell, 'tabDrag-1', side(paneOf(tester, 'alpha') ?? content(shell), to));
      }
      expect(panes(tester), _names);
      await shell.tap('paneRemove-1');
      expect(strip(tester), hasLength(2));
      expect(panes(tester), isEmpty);
      await shell.tap('tab-0');
      expect(panes(tester), hasLength(3));

      final last = tester.getRect(shell.key('tab-1'));
      await drag(shell, 'paneHandle-1', last.centerRight - const Offset(8, 0));
      expect(strip(tester), hasLength(3));

      await shell.tap('tab-0');
      await shell.tap('paneClose-1');
      await shell.tap('confirmClose');
      expect(strip(tester), hasLength(3), reason: 'the last terminal of a workspace is a plain tab again');
      expect(panes(tester), isEmpty);
      expect(shell.connector.opened.values.expand((c) => c).where((c) => c.closed), hasLength(1));
    });

    testWidgets('focus mode shows one terminal large beside a list, and the split comes back as it was', (
      tester,
    ) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      await shell.tap('splitView');
      await tester.drag(shell.key('divider-0'), const Offset(-150, 0));
      await shell.settle();
      final size = paneOf(tester, 'beta')!;
      await shell.tap('paneLarge-0');
      expect(panes(tester), ['beta']);
      expect(shell.shows('paneList'), isTrue);
      await type(shell, 'one');
      await shell.tap('paneRow-1');
      expect(panes(tester), ['alpha']);
      await type(shell, 'two');
      expect(typed(shell), {'alpha': 'two', 'beta': 'one'});
      await shell.tap('splitView');
      expect(shell.shows('paneList'), isFalse);
      expect(paneOf(tester, 'beta'), size);
    });

    testWidgets('one tab closes all of a workspace, and Ctrl+Tab goes over it as one', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      await shell.tap('splitView');
      await open(shell, ['gamma']);
      Future<void> next() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await shell.settle();
      }

      await next();
      expect(shell.shows('hostSearch'), isTrue);
      await next();
      expect(panes(tester), ['alpha', 'beta']);
      await next();
      expect(panes(tester), isEmpty);
      expect(find.byType(TerminalPanel), findsOneWidget);

      await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
      await shell.settle();
      expect(find.text('Close 2 open connections?'), findsOneWidget);
      await shell.tap('confirmClose');
      expect(strip(tester), ['gamma']);
    });

    testWidgets('chosen hosts open side by side, in a workspace of their own', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      await shell.tap('splitView');
      final open = tester.widget<HostsPage>(find.byType(HostsPage, skipOffstage: false)).onOpenSideBySide!;
      open([
        for (final name in ['gamma', 'delta', 'alpha']) shell.vault.at(shell.vault.entry<HostEntry>(name)!),
      ]);
      await shell.settle();
      await shell.tap('newWorkspace');
      expect(strip(tester), ['beta, alpha', 'gamma, delta, alpha']);
      expect(find.byType(TerminalPanel), findsNWidgets(3));

      await shell.resize(const Size(360, 740));
      open([shell.vault.at(shell.vault.entry<HostEntry>('beta')!)]);
      await shell.settle();
      expect(shell.connector.opened['beta.test'], hasLength(2));
      expect(shell.shows('sessionBack'), isTrue);
    });
  });

  group('saved workspaces', () {
    Future<WorkspaceEntry> saveAs(Shell shell, String name) async {
      await shell.tester.enterText(shell.key('workspaceName'), name);
      await shell.tap('saveWorkspaceConfirm');
      return shell.vault.workspaces.firstWhere((saved) => saved.name == name);
    }

    Future<void> closeAll(Shell shell) async {
      while (shell.shows('tab-0')) {
        await shell.tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
        await shell.settle();
        if (shell.shows('confirmClose')) await shell.tap('confirmClose');
      }
      await shell.tap('nav-hosts');
    }

    testWidgets('one comes back with its tree, sizes, and names; changes show and are saved to it or as new', (
      tester,
    ) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
      await shell.tap('tab-0');
      await drag(shell, 'tabDrag-1', side(content(shell), Alignment.centerRight));
      await drag(shell, 'tabDrag-1', side(paneOf(tester, 'beta')!, Alignment.bottomCenter));
      await tester.drag(shell.key('divider-0'), const Offset(180, 0));
      await shell.settle();
      sessionOf(tester, 'gamma').rename('logs');
      final placed = {
        for (final name in ['alpha', 'beta', 'gamma']) name: paneOf(tester, name),
      };
      expect(shell.shows('workspaceUnsaved'), isFalse, reason: 'only a saved one can have changed');
      await shell.tap('saveWorkspace');
      final saved = await saveAs(shell, 'Morning');
      expect(find.text('Saved Morning with 3 terminals.'), findsOneWidget);
      expect(strip(tester), ['Morning']);
      expect(shell.shows('saveWorkspace'), isFalse);

      await closeAll(shell);
      await shell.tap('workspace-${saved.id}');
      expect(strip(tester), ['Morning']);
      for (final MapEntry(key: name, value: at) in placed.entries) {
        expect(paneOf(tester, name)!.left, closeTo(at!.left, 3), reason: name);
        expect(paneOf(tester, name)!.top, closeTo(at.top, 3), reason: name);
      }
      expect(sessionOf(tester, 'gamma').title, 'logs');
      expect(shell.shows('workspaceUnsaved'), isFalse);

      await tester.drag(shell.key('divider-0'), const Offset(-100, 0));
      await shell.settle();
      expect(shell.shows('workspaceUnsaved'), isTrue);
      await shell.tap('workspaceUnsaved');
      expect(shell.shows('workspaceUnsaved'), isFalse);
      expect(shell.vault.workspaces, hasLength(1));
      expect(shell.vault.workspaces.single.layout!.toJson((i) => i), isNot(saved.layout!.toJson((i) => i)));

      await shell.tap('paneLarge-0');
      expect(shell.shows('workspaceUnsaved'), isTrue, reason: 'focus mode is part of what is saved');
      await menu(shell, 'tab-0', 'tabSaveAsNew');
      final second = await saveAs(shell, 'Evening');
      expect(second.focusMode, isTrue);
      expect([for (final w in shell.vault.workspaces) w.name], ['Evening', 'Morning']);
      expect(shell.vault.entry<WorkspaceEntry>(saved.id)!.focusMode, isFalse);
      expect(strip(tester), ['Evening']);
    });

    testWidgets('one that could not be written says so, and is saved once by the next try', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      await shell.tap('splitView');
      final full = (await tester.runAsync(
        () async => Directory('${(await shell.vault.resolveFile()).path}.$pid.tmp').create(),
      ))!;
      await shell.tap('saveWorkspace');
      await saveAs(shell, 'Morning');
      expect(find.textContaining('Saved Morning'), findsNothing);
      expect(find.textContaining('could not be saved'), findsOneWidget);
      expect(shell.shows('workspaceUnsaved'), isTrue);

      await tester.runAsync(full.delete);
      await shell.tap('workspaceUnsaved');
      await tester.pump(const Duration(seconds: 5));
      await shell.settle();
      expect(find.text('Saved Morning with 2 terminals.'), findsOneWidget);
      expect(shell.shows('workspaceUnsaved'), isFalse);
      expect(shell.vault.workspaces, hasLength(1));
    });

    testWidgets('one is renamed from the hosts or from its tab, and keeps its link when its panes move', (
      tester,
    ) async {
      final shell = await start(tester, opening: ['alpha', 'beta']);
      await shell.tap('splitView');
      await shell.tap('saveWorkspace');
      final saved = await saveAs(shell, 'Morning');
      await drag(shell, 'paneHandle-0', side(paneOf(tester, 'alpha')!, Alignment.bottomCenter));
      expect(strip(tester), ['Morning']);
      expect(shell.shows('workspaceUnsaved'), isTrue);

      await menu(shell, 'tab-0', 'tabRename');
      await tester.enterText(shell.key('workspaceName'), 'Noon');
      await shell.tap('saveWorkspaceConfirm');
      expect(shell.vault.workspaces.single.name, 'Noon');
      await shell.tap('nav-hosts');
      await tester.longPress(shell.key('workspace-${saved.id}'));
      await shell.settle();
      await shell.tap('renameWorkspace-${saved.id}');
      await tester.enterText(shell.key('workspaceName'), 'Evening');
      await shell.tap('saveWorkspaceConfirm');
      expect(strip(tester), ['Evening']);
      expect(shell.vault.workspaces.single.layout, isNotNull);
    });

    testWidgets('one saved by the last version still opens: its split, or its tabs in a list', (tester) async {
      final shell = await start(tester);
      WorkspaceEntry older(String id, List<int> split) =>
          VaultEntry.fromJson(id, WorkspaceEntry.recordType, {
                'name': id,
                'host_ids': ['gamma', 'gone', 'alpha'],
                'tab_names': [null, null, 'logs'],
                'split_tabs': split,
              })
              as WorkspaceEntry;
      shell.vault.putAll([
        older('Split', const [2, 0]),
        older('Tabs', const []),
      ]).ignore();
      await shell.settle();
      await shell.tap('workspace-Split');
      expect(panes(tester), ['alpha', 'gamma']);
      expect(paneOf(tester, 'alpha')!.left, lessThan(paneOf(tester, 'gamma')!.left));
      expect(sessionOf(tester, 'alpha').title, 'logs');
      expect(find.textContaining('1 terminal was not opened'), findsOneWidget);
      expect(shell.shows('workspaceUnsaved'), isFalse);
      await shell.tap('nav-hosts');
      await shell.tap('workspace-Tabs');
      expect(shell.shows('paneList'), isTrue);
      expect(shell.shows('paneRow-1'), isTrue);
    });

    testWidgets('a command with a saved password that an older one kept is not typed again', (tester) async {
      HostEntry ssh(String name) =>
          HostEntry(id: name, name: name, host: '$name.test', username: 'ops', password: testSecret());
      final shell = await Shell.start(tester, hosts: [ssh('alpha'), ssh('beta')]);
      shell.connector.gate = Completer();
      final secret = testSecret();
      shell.vault.putAll([
        IdentityEntry(id: 'db', name: 'Database', username: 'root', password: secret),
        WorkspaceEntry(id: 'w', name: 'Work', hostIds: const ['alpha', 'beta'], commands: ['mysql -p$secret', 'top']),
      ]).ignore();
      await shell.settle();
      await shell.tap('workspace-w');
      expect(sessionOf(tester, 'alpha').typeOnce == null, isTrue);
      expect(sessionOf(tester, 'beta').typeOnce, 'top');
    });

    testWidgets('local terminals are part of a workspace', (tester) async {
      final shell = await start(tester, opening: ['alpha']);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final saved =
          VaultEntry.fromJson('w', WorkspaceEntry.recordType, {
                'name': 'Mixed',
                'host_ids': ['local:posix', 'beta'],
              })
              as WorkspaceEntry;
      shell.vault.put(saved).ignore();
      await shell.settle();
      await shell.tap('nav-hosts');
      await shell.tap('workspace-w');
      expect(strip(tester), ['alpha', 'Mixed']);
      await menu(shell, 'tab-1', 'tabSaveAsNew');
      final again = await saveAs(shell, 'Again');
      expect(again.hostIds, ['local:posix', 'beta']);
      expect(find.text('Saved Again with 2 terminals.'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a local shell that is not on this computer is not opened as another, and saving keeps it', (
      tester,
    ) async {
      final shell = await start(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      shell.vault
          .put(
            VaultEntry.fromJson('w', WorkspaceEntry.recordType, {
                  'name': 'Mixed',
                  'host_ids': ['local:wsl:Debian', 'alpha', 'beta'],
                  'tab_names': ['build', null, null],
                  'layout': {
                    'axis': 'row',
                    'panes': [0, 1, 2],
                    'shares': [1, 1, 1],
                  },
                })
                as WorkspaceEntry,
          )
          .ignore();
      await shell.settle();
      await shell.tap('workspace-w');
      expect(find.byType(TerminalPanel), findsNWidgets(2));
      expect(panes(tester), ['alpha', 'beta']);
      expect(find.textContaining('1 terminal was not opened'), findsOneWidget);
      expect(shell.shows('workspaceUnsaved'), isFalse);

      await tester.drag(shell.key('divider-0'), const Offset(-100, 0));
      await shell.settle();
      await shell.tap('workspaceUnsaved');
      expect(shell.shows('workspaceUnsaved'), isFalse);
      final saved = shell.vault.entry<WorkspaceEntry>('w')!;
      expect(saved.hostIds, ['alpha', 'beta', 'local:wsl:Debian']);
      expect(saved.tabNames.last, 'build');
      expect(saved.layout!.panes, [0, 1, 2]);
      await menu(shell, 'tab-0', 'tabSaveAsNew');
      expect((await saveAs(shell, 'Again')).hostIds, saved.hostIds);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('an open local shell is saved once, also after its program was taken out of the settings', (
      tester,
    ) async {
      final shell = await start(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final device = shell.settings.value;
      await shell.settings.update(device.copyWith(localShellProgram: () => '/bin/sh'));
      shell.vault.put(const WorkspaceEntry(id: 'w', name: 'Mixed', hostIds: ['local:custom', 'alpha'])).ignore();
      await shell.settle();
      await shell.tap('workspace-w');
      await shell.settings.update(device);
      await shell.settle();
      await menu(shell, 'tab-0', 'tabSaveAsNew');
      expect((await saveAs(shell, 'Again')).hostIds, ['local:custom', 'alpha']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a connection to a host that is not saved is left out, and the message says so', (tester) async {
      final shell = await start(tester, opening: ['alpha']);
      await shell.tap('nav-hosts');
      await tester.enterText(shell.key('hostSearch'), 'telnet 10.0.0.9');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await shell.settle();
      await shell.tap('splitView');
      await shell.tap('saveWorkspace');
      final saved = await saveAs(shell, 'Half');
      expect(saved.hostIds, ['alpha']);
      expect(find.textContaining('1 was left out'), findsOneWidget);
    });
  });

  group('typing in several terminals', () {
    testWidgets('reaches the panes of the shown workspace that are not left out, and no other terminal', (
      tester,
    ) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
      await shell.tap('tab-0');
      expect(shell.shows('broadcast'), isFalse, reason: 'there is one terminal on the screen');
      await drag(shell, 'tabDrag-1', side(content(shell), Alignment.centerRight));
      await shell.tap('broadcast');
      expect(find.text('Typing goes to 2 terminals'), findsOneWidget);
      await type(shell, 'a');
      expect(typed(shell), {'alpha': 'a', 'beta': 'a', 'gamma': ''});

      await open(shell, ['delta']);
      await type(shell, 'b');
      expect(typed(shell), {'alpha': 'a', 'beta': 'a', 'gamma': '', 'delta': 'b'});

      await shell.tap('tab-0');
      await drag(shell, 'tabDrag-2', side(paneOf(tester, 'beta')!, Alignment.bottomCenter));
      await type(shell, 'c');
      expect(typed(shell)['delta'], 'bc');
      expect(typed(shell)['alpha'], 'a', reason: 'a terminal that joins the workspace does not join the typing');
      await shell.tap('paneReceives-2');
      await type(shell, 'd');
      expect(typed(shell), {'alpha': 'ad', 'beta': 'ad', 'gamma': '', 'delta': 'bcd'});

      await shell.tap('paneReceives-0');
      await type(shell, 'e');
      expect(typed(shell), {'alpha': 'ad', 'beta': 'ade', 'gamma': '', 'delta': 'bcde'});
    });

    testWidgets('a pane that is left out gets nothing more, also when it was the one typed in', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
      for (var i = 0; i < 2; i++) {
        await shell.tap('tab-0');
        await drag(shell, 'tabDrag-1', side(paneOf(tester, 'alpha') ?? content(shell), Alignment.centerRight));
      }
      await tester.tapAt(paneOf(tester, 'alpha')!.center);
      await shell.settle();
      await shell.tap('broadcast');
      await type(shell, 'a');
      await shell.tap('paneReceives-0');
      await type(shell, 'b');
      expect(typed(shell)['alpha'], 'a');
      expect([typed(shell)['beta'], typed(shell)['gamma']], ['ab', 'ab']);
    });

    testWidgets('goes on in a pane that receives it when the one typed in is closed', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma', 'delta']);
      for (final (tab, beside) in [('tabDrag-1', 'alpha'), ('tabDrag-1', 'beta'), ('tabDrag-1', 'gamma')]) {
        await shell.tap('tab-0');
        await drag(shell, tab, side(paneOf(tester, beside) ?? content(shell), Alignment.centerRight));
      }
      expect(panes(tester), hasLength(4));
      await tester.tapAt(paneOf(tester, 'alpha')!.center);
      await shell.settle();
      await shell.tap('broadcast');
      await shell.tap('paneReceives-1');
      await shell.tap('paneClose-0');
      await shell.tap('confirmClose');
      await type(shell, 'a');
      expect(
        [
          for (final name in ['beta', 'gamma', 'delta']) typed(shell)[name],
        ],
        ['', 'a', 'a'],
      );
    });

    testWidgets('the buttons of a pane act on each click', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
      for (var i = 0; i < 2; i++) {
        await shell.tap('tab-0');
        await drag(shell, 'tabDrag-1', side(paneOf(tester, 'alpha') ?? content(shell), Alignment.centerRight));
      }
      await shell.tap('broadcast');
      for (var i = 0; i < 2; i++) {
        await tester.tap(shell.key('paneReceives-1'));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Typing goes to ${2 + i} terminals'), findsOneWidget);
      }
      expect(shell.shows('paneList'), isFalse);
    });

    testWidgets('goes on through the phone view and back, with the same sessions', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
      await shell.tap('tab-0');
      await drag(shell, 'tabDrag-1', side(content(shell), Alignment.centerRight));
      await shell.tap('broadcast');
      await shell.resize(const Size(360, 740));
      await type(shell, 'a');
      expect(typed(shell), {'alpha': 'a', 'beta': 'a', 'gamma': ''});
      await shell.resize(const Size(1600, 900));
      expect(panes(tester), ['alpha', 'beta']);
      await type(shell, 'b');
      expect(typed(shell), {'alpha': 'ab', 'beta': 'ab', 'gamma': ''});
      await shell.resize(const Size(360, 740));
      await shell.tap('sessionMenu');
      await shell.tap('tabClose');
      await shell.tap('confirmClose');
      await shell.resize(const Size(1600, 900));
      expect(strip(tester), hasLength(2));
      expect(shell.connector.opened.values.map((all) => all.length), everyElement(1));
      expect(shell.connector.opened.values.expand((all) => all).where((c) => c.closed), hasLength(1));
    });

    testWidgets('ends when the vault locks, and for a pane that leaves the workspace', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
      for (var i = 0; i < 2; i++) {
        await shell.tap('tab-0');
        await drag(shell, 'tabDrag-1', side(paneOf(tester, 'alpha') ?? content(shell), Alignment.centerRight));
      }
      await shell.tap('broadcast');
      await shell.tap('paneRemove-2');
      await type(shell, 'x');
      expect(typed(shell).values.where((text) => text == 'x'), hasLength(1));
      await shell.tap('tab-0');
      expect(find.text('Typing goes to 2 terminals'), findsOneWidget);
      await shell.lock();
      await shell.unlock();
      expect(find.textContaining('Typing goes to'), findsNothing);
      await type(shell, 'y');
      expect(typed(shell).values.where((text) => text.contains('y')), hasLength(1));
    });

    testWidgets('on a phone goes to the ticked terminals', (tester) async {
      final shell = await start(tester, opening: ['alpha', 'beta', 'gamma'], size: const Size(360, 740), keyBar: true);
      await shell.tap('sessionMenu');
      await shell.tap('broadcast');
      expect(tester.widget<FilledButton>(shell.key('useChosenTerminals')).onPressed, isNull);
      await shell.tap('chooseTerminal-0');
      await shell.tap('useChosenTerminals');
      await type(shell, 'a');
      expect(typed(shell), {'alpha': 'a', 'beta': '', 'gamma': 'a'});
      await open(shell, ['delta']);
      expect(shell.shows('broadcastOff'), isFalse);
      await type(shell, 'b');
      expect(typed(shell), {'alpha': 'a', 'beta': '', 'gamma': 'a', 'delta': 'b'});
      await shell.tap('sessionBack');
      await shell.tap('placeConnections');
      await shell.tap('connection-0');
      await shell.tap('broadcastOff');
      await type(shell, 'c');
      expect(typed(shell), {'alpha': 'ac', 'beta': '', 'gamma': 'a', 'delta': 'b'});
    });
  });

  testWidgets('a snippet runs in the chosen terminals, and its variables are asked for once', (tester) async {
    final shell = await start(tester, opening: ['alpha', 'beta', 'gamma']);
    shell.vault.put(const SnippetEntry(id: 's', name: 'greet', command: 'echo {{name}}')).ignore();
    await shell.settle();
    await shell.tap('openSnippetPicker');
    await shell.tap('run-greet');
    await shell.tap('runInTerminals-greet');
    expect(tester.widget<CheckboxListTile>(shell.key('chooseTerminal-2')).value, isTrue);
    await shell.tap('chooseTerminal-0');
    await shell.tap('useChosenTerminals');
    await tester.enterText(shell.key('variable-name'), 'hi');
    await shell.tap('runWithVariables');
    expect(shell.shows('runWithVariables'), isFalse);
    expect(typed(shell), {'alpha': 'echo hi\r', 'beta': '', 'gamma': 'echo hi\r'});
  });

  testWidgets('a snippet follows the typing: what is run goes to the same terminals', (tester) async {
    final shell = await start(tester, opening: ['alpha', 'beta']);
    shell.vault.put(const SnippetEntry(id: 's', name: 'up', command: 'uptime')).ignore();
    await shell.tap('splitView');
    await shell.tap('broadcast');
    await shell.tap('openSnippetPicker');
    await shell.tap('runNow-up');
    expect(typed(shell), {'alpha': 'uptime\r', 'beta': 'uptime\r'});
  });

  testWidgets('a tab shows the title its program set, cleaned and cut, and waits at a question', (tester) async {
    final shell = await start(tester, opening: ['alpha', 'beta']);
    final alpha = shell.connector.last('alpha.test');
    String label() => tester
        .widgetList<RichText>(find.descendant(of: shell.key('tab-0'), matching: find.byType(RichText)))
        .map((text) => text.text.toPlainText())
        .firstWhere((text) => text.contains('alpha'));
    expect(label(), 'alpha');
    alpha.send('\x1b]0;vim \u202e${'x' * 300}\x07');
    await shell.settle();
    expect(label(), startsWith('alpha  \u2066vim xxx'));
    expect(label().length, lessThan(100));
    expect(label(), isNot(contains('\u202e')));
    expect(find.byTooltip('alpha\n${label().substring(7)}'), findsOneWidget);

    Finder waits() => find.descendant(of: shell.key('tab-0'), matching: shell.key('tabWaiting'));
    alpha.send('\r\nDo you want to continue? [Y/n] ');
    await shell.settle();
    expect(waits(), findsOneWidget);
    alpha.send('y\r\nUnpacking\r\n');
    await shell.settle();
    expect(waits(), findsNothing);
  });
}
