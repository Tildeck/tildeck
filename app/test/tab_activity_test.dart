import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ui/session_tab.dart';

import 'fake_shell.dart';

void main() {
  Future<void> type(WidgetTester tester, FakeShell shell, String text) async {
    for (final character in text.split('')) {
      shell.session.terminal.textInput(character);
      await tester.pump();
    }
  }

  Future<(FakeShell, TerminalTab)> open(WidgetTester tester, {String prompt = r'ops@web:~$ '}) async {
    final shell = FakeShell(prompt: prompt);
    await shell.open(tester);
    return (shell, TerminalTab(shell.session));
  }

  Future<void> run(WidgetTester tester, FakeShell shell, String command) async {
    shell.echoes = true;
    await type(tester, shell, command);
    shell.echoes = false;
    await type(tester, shell, '\r');
    shell.print('\r\n');
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> say(WidgetTester tester, FakeShell shell, String text) async {
    shell.print(text);
    await tester.pump();
  }

  testWidgets('a tab says what runs in it until the prompt is back, also in another folder', (tester) async {
    final (shell, tab) = await open(tester);
    var changes = 0;
    tab.changes.addListener(() => changes++);
    expect(tab.program, isNull);

    await run(tester, shell, 'make deploy');
    expect(tab.program, 'make deploy');
    changes = 0;
    await say(tester, shell, 'ops@web:~ is only the start\r\nBuilding\r\n');
    expect(tab.program, 'make deploy');
    await say(tester, shell, r'ops@web:/srv$ ');
    expect(tab.program, isNull);
    expect(changes, greaterThan(0));

    await run(tester, shell, 'top');
    await say(tester, shell, '\x1b[?1049h${shell.prompt}');
    expect(tab.program, 'top', reason: 'a program over the whole window has no prompt');
    await say(tester, shell, '\x1b[?1049l${shell.prompt}');
    expect(tab.program, isNull);
  });

  testWidgets('a command that ends at once does not flash on the tab', (tester) async {
    final (shell, tab) = await open(tester);
    final shown = <String?>{};
    tab.changes.addListener(() => shown.add(tab.program));
    await type(tester, shell, 'ls\r');
    expect(shell.commands, ['ls']);
    await tester.pump(const Duration(seconds: 1));
    expect(shown, {null});
  });

  testWidgets('the title of the program comes before its command, and the title of the shell after it', (tester) async {
    final (shell, tab) = await open(tester);
    await say(tester, shell, '\x1b]0;ops@web: ~\x07');
    expect(tab.program, 'ops@web: ~');
    await run(tester, shell, 'vim notes.txt');
    expect(tab.program, 'vim notes.txt');
    await say(tester, shell, '\x1b]0;notes.txt - VIM\x07');
    expect(tab.program, 'notes.txt - VIM');
  });

  testWidgets('a shell that reports its folder shows it on the tab', (tester) async {
    final (shell, tab) = await open(tester, prompt: '> ');
    await say(tester, shell, '\x1b]7;file://web/srv/my%20site\x07');
    expect((tab.program, tab.folder), ('my site', '/srv/my site'));
    await run(tester, shell, 'make');
    expect((tab.program, tab.folder), ('make', '/srv/my site'));
    await say(tester, shell, '\x1b]7;file://web/srv/my%20site\x07');
    expect(tab.program, 'my site', reason: 'the shell reports the folder at every prompt');
    await say(tester, shell, '\x1b]7;file://web/\x07');
    expect(tab.program, '/');
  });

  testWidgets('a lost connection leaves no command on the tab', (tester) async {
    final (shell, tab) = await open(tester);
    await run(tester, shell, 'make');
    shell.session.disconnect();
    await tester.pump();
    expect(tab.program, isNull);
  });
}
