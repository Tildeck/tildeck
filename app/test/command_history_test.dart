import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/command_history.dart';
import 'package:tildeck/vault/command_store.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

/// Real file work finishes outside the fake clock.
Future<void> waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

TerminalSession _session() => TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops'));

void _ran(TerminalSession session, String command) => session.commands
  ..remove(command)
  ..add(command);

Future<PersonalVault> _vault(WidgetTester tester) async {
  final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-commands')))!;
  addTearDown(() => dir.delete(recursive: true));
  return (await tester.runAsync(() async {
    final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await v.load();
    await v.create(testSecret());
    return v;
  }))!;
}

void main() {
  test('commands run in a session are kept once each, newest last, then the server\'s own', () {
    final session = _session();
    _ran(session, 'ls -la');
    _ran(session, 'df -h');
    _ran(session, 'ls -la');
    expect(session.commands, ['df -h', 'ls -la']);

    session.history = ['uptime', 'df -h'];
    expect(recentCommands(session), ['ls -la', 'df -h', 'uptime'], reason: "this session's first, then the server's");
    expect(recentCommands(session, saved: ['free -m', 'uptime']), ['free -m', 'uptime', 'df -h']);
  });

  testWidgets('a recent command is saved as a snippet with it filled in', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await _vault(tester);
    final session = _session();
    _ran(session, 'journalctl -u nginx -f');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(onPressed: () => showCommandHistory(context, vault, session), child: const Text('open')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('journalctl -u nginx -f'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('saveCommand-0')));
    await tester.pumpAndSettle();
    final command = find.descendant(of: find.byType(Dialog), matching: find.text('journalctl -u nginx -f'));
    expect(command, findsOneWidget, reason: 'the editor starts with the command');
    await tester.enterText(find.byKey(const ValueKey('snippetName')), 'Follow nginx');
    await tester.tap(find.byKey(const ValueKey('saveSnippet')));
    await waitFor(tester, () => vault.snippets.isNotEmpty);
    expect((vault.snippets.single.name, vault.snippets.single.command), ('Follow nginx', 'journalctl -u nginx -f'));
  });

  testWidgets('a terminal inside a container does not offer what ran on its server', (tester) async {
    final vault = await _vault(tester);
    final store = CommandStore(vault)..add('web', 'systemctl reboot');
    await tester.runAsync(() async {
      await vault.put(const HostEntry(id: 'web', name: 'web', host: 'web.example.com', username: 'ops'));
      await store.save();
    });
    addTearDown(store.dispose);
    const target = ConnectionTarget(host: 'web.example.com', username: 'ops', hostId: 'web');
    final server = TerminalSession(target);
    final inside = TerminalSession(target, container: (origin: server, command: 'docker exec'));
    addTearDown(server.dispose);
    addTearDown(inside.dispose);
    for (final (session, offered) in [(server, findsOneWidget), (inside, findsNothing)]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CommandList(vault: vault, session: session, store: store),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('systemctl reboot'), offered);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
