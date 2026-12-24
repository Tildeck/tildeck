import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_shell.dart';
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

  testWidgets('without a saved password it says how to save one', (tester) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell();
    await showPanel(tester, shell, phone: true);
    await openList(tester);
    expect(find.textContaining('No password is saved for this host.'), findsOneWidget);
  });
}
