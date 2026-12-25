import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/terminal_for_readers.dart';

import 'fake_shell.dart';

void main() {
  testWidgets('a screen reader reads the visible lines, renewed at most twice a second', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    String read() => tester.getSemantics(find.byType(TerminalForReaders)).value;
    expect(read(), r'ops@web:~$');

    shell.print('uptime\r\n \ue0b0 up 3 days\r\n');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    final first = read();
    expect(first, 'ops@web:~\$ uptime\n  up 3 days');
    shell.print('load 0.1\r\n');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(read(), first, reason: 'too soon');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(read(), '$first\nload 0.1');
  });

  testWidgets('a screen reader follows the scrolling', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    shell.print([for (var i = 0; i < 200; i++) 'line $i\r\n'].join());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    List<String> read() => tester.getSemantics(find.byType(TerminalForReaders)).value.split('\n');
    expect(read().last, 'line 199');
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect((read().contains('line 199'), read().any((line) => line == 'line 1')), (false, true));
  });

  testWidgets('nothing is read out of the terminal when no screen reader is on', semanticsEnabled: false, (
    tester,
  ) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    await tester.pump(const Duration(seconds: 1));
    final node = find.descendant(of: find.byType(TerminalForReaders), matching: find.byType(Semantics)).first;
    expect(tester.widget<Semantics>(node).properties.value, isNull);
    final handle = tester.ensureSemantics();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.widget<Semantics>(node).properties.value, contains('ops@web'));
    handle.dispose();
    await tester.pump();
    expect(tester.widget<Semantics>(node).properties.value, isNull);
  });
}
