import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'golden_test.dart' show loadFonts, screen;
import 'test_secrets.dart';
import 'waits.dart';

const phone = Size(360, 740), desktop = Size(1280, 800);

Finder byKey(String key) => find.byKey(ValueKey(key));
bool shows(String key) => byKey(key).evaluate().isNotEmpty;

Future<void> until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 700 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<PersonalVault> openVault(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-snippets')))!;
  addTearDown(() => dir.delete(recursive: true));
  return (await tester.runAsync(() async {
    final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await v.load();
    await v.create(testSecret());
    for (final (name, group) in [('Alpha', 'Web'), ('Beta', 'Web'), ('Gamma', '')]) {
      await v.put(
        HostEntry(
          id: name,
          name: name,
          group: group,
          host: '127.0.0.1',
          port: 1,
          username: 'ops',
          password: testSecret(),
        ),
      );
    }
    for (final s in const [
      SnippetEntry(id: 's1', name: 'Restart', command: 'systemctl restart nginx', folder: 'Nginx'),
      SnippetEntry(id: 's2', name: 'Uptime', command: 'uptime'),
      SnippetEntry(id: 's3', name: 'Logs', command: 'journalctl -u {{service}} -f'),
    ]) {
      await v.put(s);
    }
    return v;
  }))!;
}

Widget app(PersonalVault vault) => TildeckApp(
  vault: vault,
  commonPasswords: CommonPasswords({}),
  checker: ServerChecker(),
  connector: SshConnector(knownHosts: MemoryKnownHosts()),
  showKeyBar: false,
  initialLocale: const Locale('en'),
);

List<TerminalSession> sessions(WidgetTester tester) => [
  for (final p in tester.widgetList<TerminalPanel>(find.byType(TerminalPanel))) p.session,
];

StringBuffer listen(TerminalSession session) {
  final sent = StringBuffer();
  session.terminal.onOutput = sent.write;
  return sent;
}

void main() {
  setUpAll(loadFonts);

  Future<PersonalVault> page(WidgetTester tester, Size size) async {
    final vault = await openVault(tester, size);
    await tester.pumpWidget(screen('en', ThemeMode.light, SnippetsPage(vault: vault)));
    await tester.pumpAndSettle();
    return vault;
  }

  testWidgets('snippets are searched by name, command and folder', (tester) async {
    await page(tester, phone);
    await tester.enterText(byKey('searchSnippets'), 'journal');
    await tester.pumpAndSettle();
    expect((shows('snippet-Logs'), shows('snippet-Restart'), shows('snippet-Uptime')), (true, false, false));
    await tester.enterText(byKey('searchSnippets'), 'nginx');
    await tester.pumpAndSettle();
    expect((shows('snippet-Logs'), shows('snippet-Restart')), (false, true));
  });

  testWidgets('a folder is made, renamed with its snippets, and deleted without them', (tester) async {
    final vault = await page(tester, phone);
    await tester.tap(byKey('snippetsMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('newSnippetFolder'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('folderName'), 'Backups');
    await tester.tap(byKey('saveFolderName'));
    await until(tester, () => shows('snippetFolder-Backups'));

    await tester.tap(byKey('folderMenu-Nginx'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('renameFolder'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('folderName'), 'Web servers');
    await tester.tap(byKey('saveFolderName'));
    await until(tester, () => vault.entry<SnippetEntry>('s1')!.folder == 'Web servers');

    await tester.tap(byKey('folderMenu-Web servers'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteFolder'));
    await until(tester, () => find.byType(SnackBarAction).evaluate().isNotEmpty);
    expect(vault.entry<SnippetEntry>('s1')!.folder, '', reason: 'the snippet stays');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SnackBarAction));
    await until(tester, () => vault.entry<SnippetEntry>('s1')!.folder == 'Web servers');
  });

  testWidgets('several snippets are moved to a new folder, and deleted ones come back with undo', (tester) async {
    final vault = await page(tester, phone);
    await tester.longPress(byKey('snippet-Uptime'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('snippet-Logs'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(byKey('moveSnippets'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('moveToNew'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('folderName'), 'Daily');
    final uptime = vault.entry<SnippetEntry>('s2')!;
    await tester.runAsync(() => vault.put(uptime.copyWith(command: 'uptime --pretty')));
    await tester.tap(byKey('saveFolderName'));
    await until(tester, () => shows('snippetFolder-Daily') && !shows('selectionBar'));
    expect(vault.snippets.where((s) => s.folder == 'Daily'), hasLength(2));
    expect(
      vault.entry<SnippetEntry>('s2')!.command,
      'uptime --pretty',
      reason: 'it arrived before the folder was named',
    );

    await tester.longPress(byKey('snippet-Uptime'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteSnippets'));
    await until(tester, () => find.byType(SnackBarAction).evaluate().isNotEmpty);
    expect((vault.entry<SnippetEntry>('s2'), shows('selectionBar')), (null, false));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SnackBarAction));
    await until(tester, () => vault.entry<SnippetEntry>('s2') != null);
  });

  testWidgets('the editor explains variables, adds one, and names those it finds', (tester) async {
    await page(tester, phone);
    await tester.tap(byKey('snippet-Uptime'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Write {{name}} where a value changes'), findsOneWidget);
    expect(find.textContaining('Write {{!name}} to send the braces'), findsOneWidget);
    await tester.ensureVisible(byKey('addVariable'));
    await tester.tap(byKey('addVariable'));
    await tester.pumpAndSettle();
    expect(find.text('uptime{{name}}'), findsOneWidget);
    expect(byKey('asksFor-name'), findsOneWidget);
  });

  testWidgets('the hosts of a snippet are chosen, and cleared, in its editor', (tester) async {
    final vault = await page(tester, phone);
    Future<void> openHosts() async {
      await tester.ensureVisible(byKey('snippetHosts'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('snippetHosts'));
      await tester.pumpAndSettle();
    }

    Future<void> save(List<String> targets) async {
      await tester.tap(byKey('saveSnippet'));
      await until(tester, () => listEquals(vault.entry<SnippetEntry>('s2')!.targets, targets));
      await tester.pumpAndSettle();
    }

    await tester.tap(byKey('snippet-Uptime'));
    await tester.pumpAndSettle();
    await openHosts();
    await tester.tap(byKey('chooseGroup-Web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runOnChosen'));
    await tester.pumpAndSettle();
    expect(find.text('Alpha, Beta'), findsOneWidget);
    await save(['Alpha', 'Beta']);

    await until(tester, () => shows('snippet-Uptime'));
    await tester.tap(byKey('snippet-Uptime'));
    await tester.pumpAndSettle();
    expect(find.text('Alpha, Beta'), findsOneWidget);
    await openHosts();
    await tester.tap(byKey('chooseGroup-Web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runOnChosen'));
    await tester.pumpAndSettle();
    await save([]);
  });

  Future<void> connect(WidgetTester tester, String host) async {
    await until(tester, () => shows('host-$host'));
    await tester.tap(byKey('host-$host'));
    await until(
      tester,
      () =>
          sessions(tester).isNotEmpty &&
          sessions(tester).single.target.hostId == host &&
          sessions(tester).single.state == SessionState.closed,
    );
    sessions(tester).single
      ..state = SessionState.connected
      ..rename('Connected');
    await tester.pumpAndSettle();
  }

  testWidgets('the phone picker previews on a long press, and pastes without running', (tester) async {
    final vault = await openVault(tester, phone);
    await tester.pumpWidget(app(vault));
    await connect(tester, 'Alpha');
    final sent = listen(sessions(tester).single);

    await tester.tap(byKey('openSnippetPicker'));
    await tester.pumpAndSettle();
    await tester.longPress(byKey('run-Uptime'));
    await tester.pumpAndSettle();
    expect(byKey('snippetPreview'), findsOneWidget);
    await tester.tap(byKey('paste-Uptime'));
    await tester.pumpAndSettle();
    expect('$sent', contains('uptime'));
    expect('$sent', isNot(contains('\r')));

    await tester.tap(byKey('openSnippetPicker'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('searchSnippets'), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget);
  });

  testWidgets('on the desktop Ctrl+Shift+S keeps the snippets and commands beside the terminal', (tester) async {
    final vault = await openVault(tester, desktop);
    await tester.pumpWidget(app(vault));
    await connect(tester, 'Alpha');
    final session = sessions(tester).single;
    final sent = listen(session);

    Future<void> shortcut() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await shortcut();
    expect(byKey('terminalSidePanel'), findsOneWidget);
    await tester.tap(byKey('run-Logs'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('paste-Logs'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('variable-service'), 'nginx');
    await tester.tap(byKey('runWithVariables'));
    await tester.pumpAndSettle();
    expect('$sent', contains('journalctl -u nginx -f'));
    expect(byKey('terminalSidePanel'), findsOneWidget, reason: 'it stays open');

    session.onCommand!('free -m');
    await tester.tap(byKey('openCommands'));
    await tester.pumpAndSettle();
    expect(find.text('free -m'), findsOneWidget);
    await tester.tap(byKey('nav-hosts'));
    await tester.pumpAndSettle();
    expect(byKey('terminalSidePanel'), findsNothing, reason: 'only beside a terminal');
    await connect(tester, 'Beta');
    expect(find.text('free -m'), findsNothing, reason: 'another host');
    await tester.tap(byKey('commandsEverywhere'));
    await tester.pumpAndSettle();
    expect(find.text('free -m'), findsOneWidget);
    expect(find.descendant(of: byKey('command-0'), matching: find.text('Alpha')), findsOneWidget);

    await tester.tap(byKey('clearCommands'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('confirmClearCommands'));
    await tester.pumpAndSettle();
    expect(find.text('free -m'), findsNothing);
    await shortcut();
    expect(byKey('terminalSidePanel'), findsNothing);
  });

  testWidgets('a snippet runs on several hosts from its page, side by side, and remembers them', (tester) async {
    final vault = await openVault(tester, desktop);
    await tester.pumpWidget(app(vault));
    await until(tester, () => shows('nav-snippets'));
    await tester.tap(byKey('nav-snippets'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runSnippet-Uptime'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('searchTargets'), 'beta');
    await tester.pumpAndSettle();
    expect((shows('chooseHost-Beta'), shows('chooseHost-Alpha')), (true, false));
    await tester.enterText(byKey('searchTargets'), '');
    await tester.pumpAndSettle();
    await tester.tap(byKey('chooseGroup-Web'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runOnChosen'));
    await until(tester, () => sessions(tester).length == 2);
    expect({for (final s in sessions(tester)) s.target.hostId}, {'Alpha', 'Beta'});
    expect(vault.entry<SnippetEntry>('s2')!.targets, unorderedEquals(['Alpha', 'Beta']));

    await tester.tap(byKey('nav-snippets'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runSnippet-Uptime'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(byKey('chooseHost-Alpha')).value, isTrue);
    expect(tester.widget<CheckboxListTile>(byKey('chooseHost-Gamma')).value, isFalse);
  });

  testWidgets('a phone runs a snippet on hosts from the Snippets page', (tester) async {
    final vault = await openVault(tester, phone);
    await tester.pumpWidget(app(vault));
    await until(tester, () => shows('openMenu'));
    await tester.tap(byKey('openMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('nav-snippets'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runSnippet-Uptime'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('chooseAllHosts'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('runOnChosen'));
    await until(tester, () => sessions(tester).isNotEmpty && find.byType(SnippetsPage).evaluate().isEmpty);
    expect(find.descendant(of: byKey('sessionCount'), matching: find.text('3')), findsOneWidget);
  });

  testWidgets('a startup snippet asks for its values before the host connects', (tester) async {
    final vault = await openVault(tester, desktop);
    await tester.runAsync(() async {
      final alpha = vault.entry<HostEntry>('Alpha')!;
      await vault.put(HostEntry.fromJson('Alpha', {...alpha.dataJson(), 'startup_snippet_id': 's3'}));
    });
    await tester.pumpWidget(app(vault));
    await until(tester, () => shows('host-Alpha'));
    await tester.tap(byKey('host-Alpha'));
    await until(tester, () => shows('variable-service'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sessions(tester), isEmpty, reason: 'cancelled');

    await tester.tap(byKey('host-Alpha'));
    await until(tester, () => shows('variable-service'));
    await tester.enterText(byKey('variable-service'), 'nginx');
    await tester.tap(byKey('runWithVariables'));
    await until(tester, () => sessions(tester).isNotEmpty);
    expect(sessions(tester).single.target.startupCommand, 'journalctl -u nginx -f');

    await until(tester, () => shows('reconnectNow'));
    final log = sessions(tester).single.connectionLog;
    await tester.tap(byKey('reconnectNow'));
    await until(tester, () {
      final session = sessions(tester).single;
      return session.connectionLog != log && session.state == SessionState.closed;
    });
    expect(shows('variable-service'), isFalse, reason: 'the values were given already');
    expect(sessions(tester).single.target.startupCommand, 'journalctl -u nginx -f');

    final moved = vault.entry<HostEntry>('Alpha')!.copyWith(port: 2);
    await tester.untilDone(() => vault.put(moved), 'the new address to be saved');
    await tester.tap(byKey('reconnectNow'));
    await until(tester, () => shows('variable-service'));
    expect(sessions(tester).single.target.port, 1, reason: 'the new address waits for its own values');
    await tester.enterText(byKey('variable-service'), 'redis');
    await tester.tap(byKey('runWithVariables'));
    await until(tester, () {
      final session = sessions(tester).single;
      return session.target.port == 2 && session.state == SessionState.closed;
    });
    expect(sessions(tester).single.target.startupCommand, 'journalctl -u redis -f');
  });
}
