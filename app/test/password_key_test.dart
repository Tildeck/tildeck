import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/command_history.dart';
import 'package:tildeck/ui/session_tab.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_shell.dart';
import 'log_support.dart';
import 'test_secrets.dart';

void main() {
  Finder byKey(String key) => find.byKey(ValueKey(key));
  final own = testSecret(), root = testSecret();
  final identities = [IdentityEntry(id: 'b', name: 'Database root', username: 'root', password: root)];

  Future<void> openList(WidgetTester tester) async {
    await tester.ensureVisible(byKey('key-action:password'));
    await tester.tap(byKey('key-action:password'));
    await tester.pumpAndSettle();
  }

  testWidgets('at a password prompt the chosen password is typed at once, without Enter', (tester) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell(password: own);
    await showPanel(tester, shell, phone: true, identities: identities);
    shell
      ..echoes = false
      ..print('\r\n[sudo] password for ops: ');
    await tester.pumpAndSettle();
    await openList(tester);
    expect(find.text("This host's password"), findsOneWidget);
    await tester.tap(find.text('Database root'));
    await tester.pumpAndSettle();
    expect(shell.sent == root, isTrue);
  });

  testWidgets('elsewhere it asks first, and what was typed is not kept among the commands', (tester) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell(password: own);
    await showPanel(tester, shell, phone: true, identities: identities);
    final commands = <String>[];
    shell.session.onCommand = commands.add;

    await openList(tester);
    await tester.tap(find.text("This host's password"));
    await tester.pumpAndSettle();
    expect(find.text('Type the password here?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(shell.sent, isEmpty);

    await openList(tester);
    await tester.tap(find.text("This host's password"));
    await tester.pumpAndSettle();
    await tester.tap(byKey('confirmTypePassword'));
    await tester.pumpAndSettle();
    expect(shell.sent == own, isTrue);
    shell.session.terminal.textInput('\r');
    await tester.pumpAndSettle();
    expect(shell.commands.single == own, isTrue, reason: 'the shell did run it');
    expect(commands, isEmpty);
    expect(shell.session.commands.isEmpty, isTrue);

    shell.session.terminal.textInput('ls');
    shell.session.terminal.textInput('\r');
    await tester.pumpAndSettle();
    expect(commands, ['ls']);
  });

  Future<Future<String> Function()> record(WidgetTester tester, FakeShell shell) async {
    final log = (await tester.runAsync(() async => (await newLogs()).$1.start('web', DateTime(2026))))!;
    shell.session.log = log;
    return () async {
      var closed = false;
      unawaited(log.close().whenComplete(() => closed = true));
      for (var i = 0; i < 200 && !closed; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(closed, isTrue);
      return (await tester.runAsync(log.file.readAsString))!;
    };
  }

  testWidgets('a password typed where the terminal echoes is not in the session log, nor when the shell repeats it', (
    tester,
  ) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell(password: own);
    final recorded = await record(tester, shell);
    await showPanel(tester, shell, phone: true, identities: identities);
    await openList(tester);
    await tester.tap(find.text('Database root'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('confirmTypePassword'));
    await tester.pumpAndSettle();
    expect(shell.session.terminal.buffer.getText().contains(root), isTrue, reason: 'the screen does show it');
    shell.print('\r\nbash: $root: command not found\r\n${shell.prompt}');
    await tester.pumpAndSettle();
    final text = await recorded();
    expect(text.contains(root), isFalse);
    expect(text, startsWith(shell.prompt));
    expect(text, endsWith(': command not found\n${shell.prompt}'));
  });

  testWidgets('a password filled at a prompt that echoes is not in the session log', (tester) async {
    final shell = FakeShell(password: own);
    final recorded = await record(tester, shell);
    await showPanel(tester, shell);
    shell.print('\r\nPassword: ');
    await tester.pumpAndSettle();
    shell.session.fillPassword();
    await tester.pumpAndSettle();
    expect(shell.commands.single == own, isTrue);
    final text = await recorded();
    expect(text.contains(own), isFalse);
    expect(text, contains('Password: '));
  });

  testWidgets('a typed password stays out of the session log also when the server shows it after a new connection', (
    tester,
  ) async {
    final shell = FakeShell(password: own);
    final recorded = await record(tester, shell);
    await showPanel(tester, shell);
    shell.session
      ..typePassword(own)
      ..disconnect()
      ..log!.add('$own, again');
    final text = await recorded();
    expect(text.contains(own), isFalse);
    expect(text, endsWith('********, again'));
  });

  testWidgets('a saved password that the server recalls from an earlier connection is not in the session log', (
    tester,
  ) async {
    final shell = FakeShell(password: own);
    final recorded = await record(tester, shell);
    await showPanel(tester, shell);
    shell
      ..showLine('mysql -p$own')
      ..print('\r\n${shell.prompt}');
    await tester.pumpAndSettle();
    final text = await recorded();
    expect(text.contains(own), isFalse);
    expect(text, endsWith('mysql -p********\n${shell.prompt}'));
  });

  testWidgets('a password typed as part of a command comes back in no title and no suggestion', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    final tab = TerminalTab(shell.session);
    shell.session.typePassword(own);
    final command = 'true && mysql -p$own';
    shell.print('\x1b]2;$command\x07');
    await tester.pumpAndSettle();
    expect(tab.program == null, isTrue);
    shell.session.history = ['ls', command];
    expect(recentCommands(shell.session, saved: [command]), ['ls']);
    shell.print('\x1b]2;vim\x07');
    await tester.pumpAndSettle();
    expect(tab.program, 'vim');
  });

  testWidgets('a saved password that an earlier connection left in the history is not suggested or kept', (
    tester,
  ) async {
    final shell = FakeShell(password: own);
    await showPanel(tester, shell, savedCommands: () => ['mysqldump -p$own', 'mysqladmin status']);
    shell.session
      ..history = ['mysql -p$own', 'mysql --version']
      ..commands.addAll(['mysqlcheck -p$own', 'mysqlshow']);
    shell.session.terminal.textInput('mysql');
    await tester.pumpAndSettle();
    expect(find.textContaining('mysql', findRichText: true), findsWidgets);
    for (final shown in tester.widgetList<Text>(find.byType(Text))) {
      expect(shown.data?.contains(own) ?? false, isFalse);
    }
    for (final other in ['mysql --version', 'mysqladmin status', 'mysqlshow']) {
      expect(find.text(other), findsOneWidget);
    }
    shell.session.terminal.textInput(' -p$own');
    await tester.pump();
    expect(shell.session.lineToComplete() == null, isTrue);
    shell.session.terminal.textInput('\r');
    await tester.pumpAndSettle();
    expect(shell.session.commands.length, 2);
  });

  testWidgets('without a saved password it says how to save one', (tester) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell();
    await showPanel(tester, shell, phone: true);
    await openList(tester);
    expect(find.textContaining('No password is saved for this host.'), findsOneWidget);
  });
}
