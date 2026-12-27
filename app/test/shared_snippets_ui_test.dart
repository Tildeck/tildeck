import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/quick_target.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/ui/account_page.dart' show SyncServices;
import 'package:tildeck/ui/host_editor_page.dart';
import 'package:tildeck/ui/item_card.dart';
import 'package:tildeck/ui/sessions_page.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'shell_harness.dart' show FakeConnector, telnetHost;
import 'teams_support.dart';

const restart = SnippetEntry(id: 'restart', name: 'Restart', command: 'systemctl restart nginx', folder: 'Nginx');
const logs = SnippetEntry(id: 'logs', name: 'Logs', command: 'journalctl -f');
const uptime = SnippetEntry(id: 'uptime', name: 'Uptime', command: 'uptime', folder: 'Nginx');

typedef Run = ({SnippetEntry snippet, List<HostPlace> hosts});

void main() {
  Future<List<Run>> showSnippets(WidgetTester tester, PersonalVault vault, {bool desktop = true}) async {
    tester.window(desktop ? desktopWindow : phoneScreen);
    final runs = <Run>[];
    await tester.pumpWidget(
      localized(SnippetsPage(vault: vault, onRun: (snippet, hosts) => runs.add((snippet: snippet, hosts: hosts)))),
    );
    await tester.pumpAndSettle();
    return runs;
  }

  Future<void> lock(WidgetTester tester, TeamDevice device) async {
    device.vault.lock();
    await tester.pumpAndSettle();
  }

  String only(TeamDevice device) => 'showVault-${device.shared.vaultId}';
  String inShared(TeamDevice device, String name) => device.shared.refTo(name);

  testWidgets('the snippets of every vault are listed with their own folders, or those of one vault', (tester) async {
    final dana = await tester.withSharedVault([restart, logs], personal: [uptime]);
    await showSnippets(tester, dana.vault);
    final shared = inShared(dana, 'Nginx');
    expect(byKey('vaultHeading-personal'), findsOneWidget);
    expect(byKey('vaultHeading-${dana.shared.vaultId}'), findsOneWidget);
    expect(byKey('vaultBadge-${dana.shared.vaultId}'), findsNWidgets(2));
    expect(
      find.descendant(of: byKey('dropFolder-Nginx'), matching: byKey('snippet-Uptime')),
      findsOneWidget,
      reason: 'a folder belongs to its vault, also when both have one of that name',
    );
    expect(
      find.descendant(of: byKey('dropFolder-$shared'), matching: byKey('snippet-${inShared(dana, 'Restart')}')),
      findsOneWidget,
    );

    await tester.tapKey('showVault-personal');
    expect(byKey('snippetFolder-$shared'), findsNothing);
    expect(byKey('snippet-Uptime'), findsOneWidget);
    await tester.tapKey(only(dana));
    expect(byKey('snippet-Uptime'), findsNothing);
    expect(byKey('vaultHeading-${dana.shared.vaultId}'), findsNothing);
  });

  testWidgets('a search stays when a vault without a snippet is shown', (tester) async {
    final dana = await tester.withSharedVault([restart, logs]);
    await showSnippets(tester, dana.vault);
    await tester.type('searchSnippets', 'journal');
    await tester.tapKey('showVault-personal');
    expect(find.text('No matches'), findsOneWidget);
    await tester.tapKey('showVault-all');
    expect(find.text('journal'), findsOneWidget);
    expect(byKey('snippet-${inShared(dana, 'Restart')}'), findsNothing);
    expect(byKey('snippet-${inShared(dana, 'Logs')}'), findsOneWidget);
  });

  testWidgets('without a team the page says nothing about vaults', (tester) async {
    await showSnippets(tester, await tester.vaultWith([uptime]));
    expect(byKey('vaultSwitcher'), findsNothing);
    expect(byKey('vaultHeading-personal'), findsNothing);
    await tester.tapKey('addSnippet');
    expect(byKey('chooseVault'), findsNothing);
    await tester.tapKey('snippet-Uptime');
    expect(byKey('vaultOfEntry'), findsNothing);
    await tester.tapKey('snippetMenu-Uptime');
    expect(byKey('snippetCopyToVault'), findsNothing);
    expect(byKey('copySnippet'), findsNothing);
  });

  testWidgets('a new snippet is moved to another vault while it is empty, and saved there', (tester) async {
    final dana = await tester.withSharedVault([logs]);
    await showSnippets(tester, dana.vault);
    await tester.tapKey('addSnippet');
    await tester.choose('chooseVault', 'Production');
    expect(find.descendant(of: byKey('chooseVault'), matching: find.text('Production')), findsOneWidget);
    await tester.type('snippetName', 'Disk');
    expect(byKey('chooseVault'), findsNothing, reason: 'it holds something now');
    await tester.type('snippetCommand', 'df -h');
    await tester.tapKey('saveSnippet');
    expect(byKey('snippet-${inShared(dana, 'Disk')}'), findsOneWidget);
    expect(dana.shared.snippets.map((snippet) => snippet.name), ['Disk', 'Logs']);
    expect(dana.vault.snippets, isEmpty);
  });

  testWidgets('a snippet added from a folder stays in the vault of that folder', (tester) async {
    final dana = await tester.withSharedVault([restart], personal: [uptime]);
    await showSnippets(tester, dana.vault);
    await tester.tapKey('folderMenu-${inShared(dana, 'Nginx')}');
    await tester.tapKey('addToFolder');
    expect(byKey('chooseVault'), findsNothing);
    await tester.type('snippetName', 'Reload');
    await tester.type('snippetCommand', 'nginx -s reload');
    await tester.tapKey('saveSnippet');
    expect(dana.shared.snippets.map((snippet) => (snippet.name, snippet.folder)), [
      ('Reload', 'Nginx'),
      ('Restart', 'Nginx'),
    ]);
  });

  testWidgets('a folder is renamed and deleted in its own vault only', (tester) async {
    final dana = await tester.withSharedVault([restart], personal: [uptime]);
    await showSnippets(tester, dana.vault);
    await tester.tapKey('folderMenu-${inShared(dana, 'Nginx')}');
    await tester.tapKey('renameFolder');
    await tester.type('folderName', 'Web');
    await tester.tapKey('saveFolderName');
    expect(dana.shared.entry<SnippetEntry>('restart')?.folder, 'Web');
    expect(dana.vault.entry<SnippetEntry>('uptime')?.folder, 'Nginx');
    await tester.tapKey('folderMenu-Nginx');
    await tester.tapKey('deleteFolder');
    expect(dana.vault.entry<SnippetEntry>('uptime')?.folder, '');
    expect(dana.shared.entry<SnippetEntry>('restart')?.folder, 'Web');
  });

  testWidgets('an unfinished snippet of a shared vault opens again in that vault', (tester) async {
    final dana = await tester.withSharedVault([logs]);
    await showSnippets(tester, dana.vault);
    await tester.tapKey(only(dana));
    await tester.tapKey('addSnippet');
    await tester.type('snippetName', 'Disk');
    await tester.pumpWidget(localized(const SizedBox()));
    await showSnippets(tester, dana.vault);
    await tester.type('snippetCommand', 'df -h');
    await tester.tapKey('saveSnippet');
    expect(dana.shared.snippets.map((snippet) => snippet.name), ['Disk', 'Logs']);
    expect(dana.vault.snippets, isEmpty);
  });

  testWidgets('snippets of two vaults are deleted together, but not moved or copied together', (tester) async {
    final dana = await tester.withSharedVault([logs], personal: [uptime]);
    await showSnippets(tester, dana.vault);
    final shared = 'snippet-${inShared(dana, 'Logs')}';
    await tester.longPress(byKey(shared));
    await tester.pumpAndSettle();
    expect(byKey('moveSnippets'), findsOneWidget);
    expect(byKey('snippetCopyToVault'), findsOneWidget);
    await tester.tapKey('snippet-Uptime');
    expect(byKey('moveSnippets'), findsNothing);
    expect(byKey('snippetCopyToVault'), findsNothing);
    await tester.tapKey('deleteSnippets');
    expect([...dana.shared.snippets, ...dana.vault.snippets], isEmpty);
    await tester.tap(find.byType(SnackBarAction));
    await tester.saved();
    expect((dana.shared.snippets.length, dana.vault.snippets.length), (1, 1));
  });

  testWidgets('a snippet is dragged within its own vault and not into another', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final dana = await tester.withSharedVault([restart, logs], personal: [uptime]);
      await showSnippets(tester, dana.vault);
      final shared = 'snippet-${inShared(dana, 'Logs')}';
      await tester.dragWithMouse(shared, 'snippetFolder-Nginx');
      expect(dana.shared.entry<SnippetEntry>('logs')?.folder, '');
      expect(dana.vault.snippets, hasLength(1));
      await tester.dragWithMouse(shared, 'snippetFolder-${inShared(dana, 'Nginx')}');
      expect(dana.shared.entry<SnippetEntry>('logs')?.folder, 'Nginx');
      await lock(tester, dana);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a reader reads, copies and runs a snippet, and is offered no change', (tester) async {
    final web = sampleHost('web'), home = sampleHost('home');
    final noam = await tester.withSharedVault([web, restart, logs], role: TeamRole.reader, personal: [home, uptime]);
    final runs = await showSnippets(tester, noam.vault);
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    final name = inShared(noam, 'Logs');

    await tester.tapKey('snippetMenu-$name');
    for (final change in ['editSnippet', 'moveSnippet', 'deleteSnippet', 'snippetCopyToVault']) {
      expect(byKey(change), findsNothing, reason: change);
    }
    await tester.tapKey('copySnippet');
    expect(copied, ['journalctl -f']);
    expect(byKey('folderMenu-${inShared(noam, 'Nginx')}'), findsNothing);
    expect(byKey('folderMenu-Nginx'), findsOneWidget);

    await tester.longPress(byKey('snippet-$name'));
    await tester.pumpAndSettle();
    for (final change in ['moveSnippets', 'deleteSnippets', 'snippetCopyToVault']) {
      expect(byKey(change), findsNothing, reason: change);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.saved();
    expect(noam.shared.snippets, hasLength(2));
    await tester.tapKey('clearSelection');

    await tester.tapKey('snippet-$name');
    expect(byKey('saveSnippet'), findsNothing);
    await tester.tapKey('runShownSnippet');
    expect(byKey('chooseHost-home'), findsNothing, reason: 'only the hosts of its own vault');
    await tester.tapKey('chooseHost-web');
    await tester.tapKey('runOnChosen');
    expect(runs.single.snippet.id, 'logs');
    expect(runs.single.hosts.map((place) => place.vault.refTo(place.host.id)), [noam.refTo(web)]);
    expect(noam.shared.entry<SnippetEntry>('logs')?.targets, isEmpty);

    await tester.tapKey(only(noam));
    expect(tester.widget<HeaderAddButton>(byKey('addSnippet')).onPressed, isNull);
    expect(byKey('snippetsMenu'), findsNothing);
  });

  testWidgets('a run remembers its hosts in the personal vault and changes nothing for the team', (tester) async {
    final web = sampleHost('web'), home = sampleHost('home');
    final dana = await tester.withSharedVault([web, logs], personal: [home, uptime]);
    await showSnippets(tester, dana.vault);
    for (final (snippet, host) in [(inShared(dana, 'Logs'), 'web'), ('Uptime', 'home')]) {
      await tester.tapKey('runSnippet-$snippet');
      await tester.tapKey('chooseHost-$host');
      await tester.tapKey('runOnChosen');
    }
    expect(dana.shared.entry<SnippetEntry>('logs')?.targets, isEmpty);
    expect(dana.vault.entry<SnippetEntry>('uptime')?.targets, ['home']);
  });

  testWidgets('a vault without SSH hosts says why its snippet cannot run yet', (tester) async {
    final dana = await tester.withSharedVault([logs], personal: [sampleHost('home')]);
    await showSnippets(tester, dana.vault);
    await tester.tapKey('runSnippet-${inShared(dana, 'Logs')}');
    expect(find.textContaining('no SSH hosts in this vault'), findsOneWidget);
    expect(byKey('chooseHost-home'), findsNothing);
  });

  testWidgets('the startup snippet of a host is chosen from its own vault', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([web, logs], personal: [uptime]);
    tester.window(phoneScreen);
    await tester.pumpWidget(localized(HostEditorPage(vault: dana.shared, host: web)));
    await tester.pumpAndSettle();
    await tester.openPart('part-session');
    await tester.ensureVisible(byKey('startupSnippet'));
    await tester.pumpAndSettle();
    await tester.tapKey('startupSnippet');
    expect(find.text('Logs'), findsOneWidget);
    expect(find.text('Uptime'), findsNothing);
  });

  group('in a terminal', () {
    Future<TerminalSession> open(WidgetTester tester, TeamDevice device, HostEntry host, {Size? size}) async {
      tester.window(size ?? desktopWindow);
      final openedLink = ValueNotifier<QuickTarget?>(null), wantsUpdate = ValueNotifier(false);
      addTearDown(openedLink.dispose);
      addTearDown(wantsUpdate.dispose);
      await tester.pumpWidget(
        localized(
          SessionsPage(
            vault: device.vault,
            connector: FakeConnector(),
            sync: SyncServices(
              vault: device.vault,
              engine: device.engine,
              accounts: AccountService(vault: device.vault, engine: device.engine),
              teams: device.teams,
              checker: ServerChecker(),
              commonPasswords: CommonPasswords({}),
            ),
            showKeyBar: false,
            settings: DeviceSettingsStore(),
            openedLink: openedLink,
            wantsUpdate: wantsUpdate,
            logs: SessionLogs(device.vault, folder: null, keepDays: () async => null),
            onToggleLocale: () {},
            onToggleTheme: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(byKey('host-${device.shared.refTo(host.id)}'));
      TerminalSession? session;
      for (var i = 0; i < 200 && session?.state != SessionState.connected; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
        session = tester.widgetList<TerminalPanel>(find.byType(TerminalPanel)).firstOrNull?.session;
      }
      expect(session!.state, SessionState.connected);
      await tester.pump(const Duration(milliseconds: 500));
      return session;
    }

    double top(WidgetTester tester, String key) => tester.getTopLeft(byKey(key)).dy;

    testWidgets('of a shared host its snippets come first, and a reader runs those of every vault', (tester) async {
      final web = telnetHost('web');
      final noam = await tester.withSharedVault([web, restart, logs], role: TeamRole.reader, personal: [uptime]);
      final session = await open(tester, noam, web);
      final sent = StringBuffer();
      session.terminal.onOutput = sent.write;
      final panel = tester.widget<TerminalPanel>(find.byType(TerminalPanel));
      expect(panel.snippets.map((snippet) => snippet.name), ['Logs', 'Restart', 'Uptime']);

      await tester.tap(byKey('openSnippetPicker'));
      await tester.pump(const Duration(milliseconds: 500));
      final shared = 'run-${inShared(noam, 'Logs')}';
      expect(top(tester, shared), greaterThan(top(tester, 'vaultHeading-${noam.shared.vaultId}')));
      expect(top(tester, 'vaultHeading-personal'), greaterThan(top(tester, shared)));
      expect(top(tester, 'run-Uptime'), greaterThan(top(tester, 'vaultHeading-personal')));

      await tester.tap(byKey(shared));
      await tester.pump(const Duration(milliseconds: 500));
      expect(byKey('edit-${inShared(noam, 'Logs')}'), findsNothing);
      await tester.tap(byKey('previewRun-${inShared(noam, 'Logs')}'));
      await tester.pump(const Duration(milliseconds: 500));
      expect('$sent', contains('journalctl -f'));
      await tester.tap(byKey('runNow-Uptime'));
      await tester.pump(const Duration(milliseconds: 500));
      expect('$sent', contains('uptime'));
      await tester.tap(byKey('run-Uptime'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(byKey('edit-Uptime'), findsOneWidget);
      await lock(tester, noam);
    });

    testWidgets('the command palette names the vault of a shared snippet', (tester) async {
      final web = telnetHost('web');
      final dana = await tester.withSharedVault([web, logs], personal: [uptime]);
      await open(tester, dana, web);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(find.byType(TextField).last, 'journalctl');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('  ·  Production'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'uptime');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Uptime'), findsOneWidget);
      expect(find.textContaining('Personal'), findsNothing);
      await lock(tester, dana);
    });

    testWidgets('a new snippet can go to the shared vault', (tester) async {
      final web = telnetHost('web');
      final dana = await tester.withSharedVault([web, logs]);
      await open(tester, dana, web);
      await tester.tap(byKey('openSnippetPicker'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tapKey('pickerAddSnippet');
      expect(find.descendant(of: byKey('chooseVault'), matching: find.text('Personal')), findsOneWidget);
      await tester.choose('chooseVault', 'Production');
      await tester.type('snippetName', 'Disk');
      await tester.type('snippetCommand', 'df -h');
      await tester.tapKey('saveSnippet');
      expect(byKey('saveSnippet'), findsNothing);
      expect(dana.shared.snippets.map((snippet) => snippet.name), ['Disk', 'Logs']);
      expect(byKey('run-${inShared(dana, 'Disk')}'), findsOneWidget);
      await lock(tester, dana);
    });
  });
}
