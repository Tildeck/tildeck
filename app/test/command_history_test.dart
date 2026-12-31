import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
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

import 'fake_shell.dart' show FakeShell, screenSize;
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

  test('a command is offered without the characters that nobody can see', () {
    final session = _session()
      ..history = [
        'ls\x1b\x07\x9f -la',
        'cat a\u200b\u2060\u00adb\ufeff',
        'echo \u202eabc\u202c \u2066x\u2069\u061c',
        'id\u2028\u2029\tuser',
        'rm\u200d\u200c\ufe0f x',
        'cat \u0645\u06cc\u200c\u062e',
        'echo \u{1f469}\u200d\u{1f4bb}',
      ];
    expect(recentCommands(session).reversed, [
      'ls -la',
      'cat ab',
      'echo abc x',
      'id user',
      'rm x',
      'cat \u0645\u06cc\u200c\u062e',
      'echo \u{1f469}\u200d\u{1f4bb}',
    ]);
  });

  testWidgets('a command recalled on the server is kept as it can be seen', (tester) async {
    final shell = FakeShell();
    await shell.open(tester);
    shell.session.terminal.textInput('\x1b[A');
    shell.showLine('uptime\u3164');
    await tester.pump();
    shell.session.terminal.textInput('\r');
    await tester.pump();
    expect(shell.session.commands, ['uptime']);
  });

  group('Run', () {
    const command = 'systemctl restart nginx.service redis';

    Future<FakeShell> show(
      WidgetTester tester,
      List<String> history, {
      double width = 420,
      double textScale = 1,
      String locale = 'en',
    }) async {
      screenSize(tester, Size(width, 740));
      final vault = await _vault(tester);
      final shell = FakeShell();
      await shell.open(tester);
      shell.session.history = history;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          locale: Locale(locale),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: CommandList(vault: vault, session: shell.session),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return shell;
    }

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    testWidgets('starts a command at once when its row shows all of it', (tester) async {
      final shell = await show(tester, [command]);
      await tap(tester, 'runCommand-0');
      expect(find.byType(AlertDialog), findsNothing);
      expect(shell.commands, [command]);
    });

    testWidgets('shows a command first when the edge of the list hides a part of it', (tester) async {
      final shell = await show(tester, [for (var i = 0; i < 40; i++) '$command $i']);
      final first = tester.getRect(find.text('$command 39'));
      final list = tester.getRect(find.byType(ListView));
      await tester.drag(find.byType(ListView), Offset(0, list.top - first.center.dy - 20));
      await tester.pumpAndSettle();
      final cut = tester.renderObject<RenderParagraph>(find.text('$command 39'));
      expect((cut.didExceedMaxLines, cut.localToGlobal(Offset.zero).dy < list.top), (false, true));
      await tap(tester, 'runCommand-0');
      expect(shell.commands, isEmpty);
      await tap(tester, 'confirmLines');
      expect(shell.commands, ['$command 39']);
    });

    for (final (why, width, textScale, text) in [
      ('a long command', 420.0, 1.0, '$command ${'x' * 200}; reboot'),
      ('large text', 420.0, 1.6, command),
      ('a narrow screen', 260.0, 1.0, command),
    ]) {
      testWidgets('shows a command first that its row cuts because of $why', (tester) async {
        final shell = await show(tester, [text], width: width, textScale: textScale, locale: 'he');
        await tap(tester, 'runCommand-0');
        expect(shell.commands, isEmpty);
        final whole = find.byKey(const ValueKey('linesPreview'));
        expect(tester.widget<Text>(whole).data, text);
        expect(tester.widget<Text>(whole).textDirection, TextDirection.ltr);
        await tester.tap(find.byType(TextButton));
        await tester.pumpAndSettle();
        expect((shell.commands.length, shell.line), (0, ''));

        await tap(tester, 'runCommand-0');
        await tap(tester, 'confirmLines');
        expect(shell.commands, [text]);
      });
    }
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
