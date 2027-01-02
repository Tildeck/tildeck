import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/command_options.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/terminal/keyword_highlighter.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/terminal/terminal_themes.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart';

import 'fake_shell.dart';
import 'test_secrets.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await CommandOptions.load();
  });

  Finder byKey(String key) => find.byKey(ValueKey(key));

  testWidgets('Ctrl with a letter reaches the program, and the copy and paste keys are the app\'s', (tester) async {
    final clipboard = FakeClipboard(tester)..text = 'pasted';
    final shell = FakeShell()..echoes = false;
    await showPanel(tester, shell);
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(shell.sent, '\x01\x16\x03');

    shell.forget();
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    await press(tester, LogicalKeyboardKey.insert, shift: true);
    expect(shell.sent, 'pastedpasted');

    final buffer = shell.session.terminal.buffer;
    void select() => shell.session.controller.setSelection(buffer.createAnchor(0, 0), buffer.createAnchor(3, 0));
    select();
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true, shift: true);
    select();
    await press(tester, LogicalKeyboardKey.insert, ctrl: true);
    expect(clipboard.copied, ['ops', 'ops']);
    expect(shell.sent, 'pastedpasted');
    await tester.pumpAndSettle();
  });

  testWidgets('a right click pastes, or opens a menu when that is turned off', (tester) async {
    FakeClipboard(tester).text = 'uptime';
    final shell = FakeShell();
    await showPanel(tester, shell);
    await tester.tapAt(cellAt(tester, 30, 4), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(shell.sent, 'uptime');

    await showPanel(tester, shell, options: const TerminalOptions(rightClickPaste: false));
    await tester.tapAt(cellAt(tester, 30, 4), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(shell.sent, 'uptime', reason: 'nothing is pasted before it is chosen');
    await tester.tap(byKey('terminal-paste'));
    await tester.pumpAndSettle();
    expect(shell.sent, 'uptimeuptime');
  });

  testWidgets('several lines are pasted after asking, unless the program takes a paste as one', (tester) async {
    final clipboard = FakeClipboard(tester)..text = 'cd /srv\r\nrm -r cache\n';
    final shell = FakeShell();
    await showPanel(tester, shell);
    Future<void> paste() async {
      await press(tester, LogicalKeyboardKey.insert, shift: true);
      await tester.pumpAndSettle();
    }

    await paste();
    expect(find.text('Paste 2 lines?'), findsOneWidget);
    expect(shell.sent, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(shell.sent, isEmpty);
    await paste();
    await tester.tap(byKey('confirmLines'));
    await tester.pumpAndSettle();
    expect(shell.sent, 'cd /srv\rrm -r cache\r');

    shell.forget();
    clipboard.text = 'one line\n';
    await paste();
    expect(shell.sent, 'one line\r', reason: 'one line is not asked about');

    shell.forget();
    clipboard.text = 'a\nb';
    await showPanel(tester, shell, options: const TerminalOptions(confirmMultilinePaste: false));
    await paste();
    expect(shell.sent, 'a\rb', reason: 'not asked when turned off');

    shell.forget();
    await showPanel(tester, shell);
    shell.print('\x1b[?2004h');
    await tester.pump();
    await paste();
    expect(shell.sent, '\x1b[200~a\rb\x1b[201~');
  });

  testWidgets('selecting the same text again copies it again', (tester) async {
    final clipboard = FakeClipboard(tester);
    final shell = FakeShell();
    await showPanel(tester, shell, options: const TerminalOptions(copyOnSelect: true));
    final controller = shell.session.controller;
    final buffer = shell.session.terminal.buffer;
    for (var i = 0; i < 2; i++) {
      controller.setSelection(buffer.createAnchor(0, 0), buffer.createAnchor(3, 0));
      await tester.pump(const Duration(milliseconds: 400));
      controller.clearSelection();
      await tester.pump();
    }
    expect(clipboard.copied, ['ops', 'ops']);
  });

  testWidgets(
    'Ctrl+C copies selected text once, and otherwise goes to the program',
    (tester) async {
      final clipboard = FakeClipboard(tester);
      final shell = FakeShell()..echoes = false;
      await showPanel(tester, shell);
      final controller = shell.session.controller;
      final buffer = shell.session.terminal.buffer;
      controller.setSelection(buffer.createAnchor(0, 0), buffer.createAnchor(3, 0));
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      expect(clipboard.copied, ['ops']);
      expect(controller.selection, isNull);
      expect(shell.sent, isEmpty, reason: 'a held key must not stop the program after copying');

      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(shell.sent, '\x03');
      expect(clipboard.copied, ['ops']);
      await tester.pump(const Duration(seconds: 1));
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.android}),
  );

  group('links', () {
    late List<Uri> opened;
    setUp(() => opened = []);
    Future<bool> open(Uri address) async {
      opened.add(address);
      return true;
    }

    testWidgets('open with Ctrl+click on the desktop, across wrapped lines and without the punctuation after them', (
      tester,
    ) async {
      screenSize(tester, const Size(500, 400));
      final shell = FakeShell();
      await showPanel(tester, shell, openLink: open);
      const address = 'https://example.com/a/long/path/that/does/not/fit/on/one/line/of/this/screen';
      shell.print('(see $address).\r\n');
      await tester.pump();
      await tester.tapAt(cellAt(tester, 4, 1), kind: PointerDeviceKind.mouse);
      expect(opened, isEmpty, reason: 'a plain click only selects');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tapAt(cellAt(tester, 4, 1), kind: PointerDeviceKind.mouse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(opened, [Uri.parse(address)]);
    });

    testWidgets('open with a tap on a phone, after the address is shown when the text hides it', (tester) async {
      screenSize(tester, phoneSize);
      final shell = FakeShell();
      await showPanel(tester, shell, phone: true, openLink: open);
      shell.print('\r\n\x1b]8;;https://evil.example.net/x\x07https://bank.example.com\x1b]8;;\x07\r\n');
      await tester.pump();
      Future<void> tapLink() async {
        await tester.tapAt(cellAt(tester, 5, 1));
        await tester.pumpAndSettle();
      }

      await tapLink();
      expect(tester.widget<Text>(byKey('linkAddress')).data, 'https://evil.example.net/x');
      expect(opened, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      await tapLink();
      await tester.tap(byKey('confirmOpenLink'));
      await tester.pumpAndSettle();
      expect(opened, [Uri.parse('https://evil.example.net/x')]);
    });

    testWidgets('of other kinds never open', (tester) async {
      screenSize(tester, phoneSize);
      final shell = FakeShell();
      await showPanel(tester, shell, phone: true, openLink: open);
      for (final address in ['file:///etc/passwd', 'javascript:alert(1)', 'ms-settings:', 'https://']) {
        shell.print('\x1b[2J\x1b[H\x1b]8;;$address\x07open me\x1b]8;;\x07');
        await tester.pump();
        await tester.tapAt(cellAt(tester, 2, 0));
        await tester.pumpAndSettle();
        expect(find.textContaining('did not open'), findsOneWidget, reason: address);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      }
      expect(opened, isEmpty);
    });
  });

  testWidgets('a program may write the clipboard but never read it, up to a size, unless turned off', (tester) async {
    final clipboard = FakeClipboard(tester)..text = 'mine';
    final shell = FakeShell();
    await showPanel(tester, shell);
    Future<void> program(String data) async {
      shell.print('\x1b]52;c;$data\x07');
      await tester.pumpAndSettle();
    }

    await program(base64.encode(utf8.encode('caf\u00e9')));
    expect(clipboard.copied, ['caf\u00e9']);
    await program('?');
    await program('not base64!');
    await program('');
    await program(base64.encode(List.filled(300 * 1024, 65)));
    expect(clipboard.copied, hasLength(1));
    expect(shell.sent, isEmpty, reason: 'the clipboard is never sent');

    await showPanel(tester, shell, options: const TerminalOptions(programClipboard: false));
    await program(base64.encode(utf8.encode('off')));
    expect(clipboard.copied, hasLength(1));
  });

  testWidgets('the title a program sets can be followed, without control characters', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    shell.print('\x1b]0;vim: notes.txt\x07');
    await tester.pump();
    expect(shell.session.programTitle.value, 'vim: notes.txt');
    shell.print('\x1b]2;${'x' * 500}\u202egnp.exe\x07');
    await tester.pump();
    expect(shell.session.programTitle.value, 'x' * 256);
    shell.print('\x1b]2;\x07');
    await tester.pump();
    expect(shell.session.programTitle.value, isNull);
  });

  testWidgets('the folder a shell reports is known until the session ends', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    for (final (address, folder) in [
      ('file://web/srv/my%20app', '/srv/my app'),
      ('file:///var/log;old', '/var/log;old'),
      ('file:///C:/Users/ops', 'C:/Users/ops'),
      ('http://web/etc', null),
      ('file://web/srv/100% done', '/srv/100% done'),
      ('file://web/srv/\u05d0\u05d1', '/srv/\u05d0\u05d1'),
      ('file://web/a%0db', null),
      ('file://web/', '/'),
    ]) {
      shell.print('\x1b]7;$address\x07');
      await tester.pump();
      expect(shell.session.reportedFolder, folder, reason: address);
    }
    shell.session.disconnect();
    expect(shell.session.reportedFolder, isNull);
  });

  testWidgets('a program that asks for the colours gets those of the theme', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    final TerminalTheme(:background, :foreground, :cursor, :red, :brightWhite) = terminalThemes.first.theme;
    String told(Object code, Color color) {
      String pair(int shift) => ((color.toARGB32() >> shift) & 0xff).toRadixString(16).padLeft(2, '0') * 2;
      return '\x1b]$code;rgb:${pair(16)}/${pair(8)}/${pair(0)}\x1b\\';
    }

    shell.print('\x1b]11;?\x07\x1b[6n');
    await tester.pump();
    expect(
      shell.sent,
      startsWith('${told(11, background)}\x1b['),
      reason: 'answers come in the order of the questions',
    );
    shell.forget();
    shell.print('\x1b]10;?;?;?\x1b\\');
    await tester.pump();
    expect(shell.sent, told(10, foreground) + told(11, background) + told(12, cursor));
    shell.forget();
    shell.print('\x1b]4;1;?;15;?\x07\x1b]11;#102030\x07\x1b]11;?\x07');
    await tester.pump();
    expect(shell.sent, told('4;1', red) + told('4;15', brightWhite) + told(11, const Color(0xff102030)));
  });

  group('search', () {
    Future<void> find_(WidgetTester tester, String text) async {
      await press(tester, LogicalKeyboardKey.keyF, ctrl: true, shift: true);
      await tester.enterText(byKey('terminalSearchField'), text);
      await tester.pump();
    }

    testWidgets('jumps to the match with a tall line and large text', (tester) async {
      screenSize(tester, const Size(900, 400));
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final shell = FakeShell();
      await showPanel(tester, shell, options: const TerminalOptions(lineHeight: 1.6));
      shell.print([for (var i = 0; i < 300; i++) i == 150 ? 'needle' : 'line $i'].join('\r\n'));
      await tester.pump();
      await find_(tester, 'needle');
      final render = terminalView(tester).renderTerminal;
      final row = [
        for (var y = 0; y < shell.session.terminal.buffer.lines.length; y++)
          if (shell.session.terminal.buffer.lines[y].getText().contains('needle')) y,
      ].single;
      final top = render.getOffset(CellOffset(0, row)).dy;
      expect(top, inInclusiveRange(0, render.size.height - render.lineHeight));
    });

    testWidgets('finds text that wraps over lines, and new output as it arrives', (tester) async {
      screenSize(tester, const Size(300, 400));
      final shell = FakeShell();
      await showPanel(tester, shell);
      final columns = shell.session.terminal.viewWidth;
      shell.print('\r\n${'x' * (columns - 3)}needle\r\n');
      await tester.pump();
      await find_(tester, 'needle');
      expect(find.text('1 of 1'), findsOneWidget);
      shell.print('another needle\r\n');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('1 of 2'), findsOneWidget, reason: 'the current match stays');
    });
  });

  testWidgets('the wheel with Ctrl changes the text size of this session, and Ctrl+0 brings back the setting', (
    tester,
  ) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    double size() => tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize;
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    mouse.hover(cellAt(tester, 5, 3));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -40)));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -40)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(size(), 16);
    await press(tester, LogicalKeyboardKey.digit0, ctrl: true);
    expect(size(), 14);
    expect(shell.sent, isEmpty);
  });

  testWidgets('Shift with PgUp and Home looks back at the output, and typing returns', (tester) async {
    screenSize(tester, const Size(900, 400));
    final shell = FakeShell();
    await showPanel(tester, shell);
    shell.print('${[for (var i = 0; i < 100; i++) 'line $i'].join('\r\n')}\r\n');
    await tester.pump();
    final scroll = tester.widget<TerminalView>(find.byType(TerminalView)).scrollController!;
    await tester.pump();
    final end = scroll.position.maxScrollExtent;
    await press(tester, LogicalKeyboardKey.pageUp, shift: true);
    expect(scroll.offset, inExclusiveRange(0, end));
    await press(tester, LogicalKeyboardKey.home, shift: true);
    expect(scroll.offset, 0);
    expect(shell.sent, isEmpty);
    await press(tester, LogicalKeyboardKey.end, shift: true);
    expect(scroll.offset, end);
  });

  testWidgets('clearing leaves the line being typed and nothing above it', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    shell.print('${[for (var i = 0; i < 100; i++) 'line $i'].join('\r\n')}\r\n${shell.prompt}');
    await tester.pump();
    await press(tester, LogicalKeyboardKey.keyK, ctrl: true, shift: true);
    expect(shell.session.terminal.buffer.getText().trim(), shell.prompt.trim());

    shell.print('\r\nmore\r\n');
    await tester.pump();
    await tester.tap(byKey('terminalMenu'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('terminal-clear'));
    await tester.pumpAndSettle();
    expect(shell.session.terminal.buffer.getText(), isNot(contains('more')));
  });

  group('suggestions', () {
    Future<FakeShell> typing(WidgetTester tester, String text, {List<SnippetEntry> snippets = const []}) async {
      final shell = FakeShell();
      await showPanel(tester, shell, snippets: snippets);
      shell.session.history = ['git status', 'git push --tags', 'journalctl -f'];
      shell.session.terminal.textInput(text);
      await tester.pumpAndSettle();
      return shell;
    }

    testWidgets('the right arrow at the end of the line takes the first one, without running it', (tester) async {
      final shell = await typing(tester, 'git');
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(shell.line, 'git push --tags');
      expect(shell.commands, isEmpty);
    });

    testWidgets('the right arrow stays the program\'s inside the line', (tester) async {
      final shell = await typing(tester, 'git');
      shell.print('\b\b');
      await tester.pump();
      shell.forget();
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(shell.sent, '\x1b[C');
    });

    testWidgets('Tab completes in the shell until a suggestion is marked', (tester) async {
      final shell = await typing(tester, 'git');
      await press(tester, LogicalKeyboardKey.tab);
      expect(shell.sent, 'git\t');
      await press(tester, LogicalKeyboardKey.arrowDown, shift: true);
      await press(tester, LogicalKeyboardKey.arrowDown, shift: true);
      await press(tester, LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(shell.line, 'git status');
    });

    testWidgets('keep working after Tab and history recall changed the line', (tester) async {
      final shell = await typing(tester, 'gi');
      shell.session.terminal.keyInput(TerminalKey.tab);
      shell.showLine('git st');
      await tester.pumpAndSettle();
      expect(byKey('suggestion-0'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(shell.line, 'git status');

      shell.session.terminal.keyInput(TerminalKey.arrowUp);
      shell.showLine('ctl');
      await tester.pumpAndSettle();
      await tester.tap(byKey('suggestion-0'));
      await tester.pumpAndSettle();
      expect(shell.line, 'journalctl -f', reason: 'a match inside a command replaces the line');
    });

    testWidgets('Escape hides them until the next line', (tester) async {
      final shell = await typing(tester, 'git');
      await press(tester, LogicalKeyboardKey.escape);
      expect(byKey('suggestion-0'), findsNothing);
      expect(shell.sent, 'git', reason: 'the first Escape is for the suggestions');
      await press(tester, LogicalKeyboardKey.escape);
      expect(shell.sent, 'git\x1b');
      shell.session.terminal.textInput('\r');
      shell.session.terminal.textInput('git');
      await tester.pumpAndSettle();
      expect(byKey('suggestion-0'), findsOneWidget);
    });

    testWidgets('a snippet of several lines never runs by being chosen', (tester) async {
      const deploy = SnippetEntry(id: 's', name: 'Deploy the site', command: 'cd /srv\ngit pull\n');
      final shell = await typing(tester, 'site', snippets: [deploy]);
      await tester.tap(byKey('suggestion-0'));
      await tester.pumpAndSettle();
      expect(find.text('Run 2 lines?'), findsOneWidget);
      expect(shell.commands, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(shell.commands, isEmpty);
      expect(shell.line, 'site');

      shell.print('\x1b[?2004h');
      await tester.pump();
      shell.forget();
      await tester.tap(byKey('suggestion-0'));
      await tester.pumpAndSettle();
      expect(shell.sent, '\x7f\x7f\x7f\x7f\x1b[200~cd /srv\rgit pull\x1b[201~', reason: 'inserted, not run');
    });

    for (final (name, lineEnd) in [('LF', '\n'), ('CRLF', '\r\n'), ('CR', '\r')]) {
      for (final takesPasteAsOne in [false, true]) {
        final where = takesPasteAsOne ? 'where a paste arrives as one' : 'where each line would run';
        testWidgets('a snippet with empty lines after it ($name) only waits at the prompt, $where', (tester) async {
          for (final (command, typed) in [
            ('uptime$lineEnd$lineEnd', 'uptime'),
            ('uptime $lineEnd  $lineEnd$lineEnd', 'uptime '),
          ]) {
            final shell = await typing(
              tester,
              'upt',
              snippets: [SnippetEntry(id: 's', name: 'Up', command: command)],
            );
            if (takesPasteAsOne) shell.print('\x1b[?2004h');
            await tester.pump();
            await tester.tap(byKey('suggestion-0'));
            await tester.pumpAndSettle();
            expect(byKey('confirmLines'), findsNothing);
            expect(shell.commands, isEmpty);
            expect(shell.line, typed);
          }

          final steps = SnippetEntry(id: 's', name: 'Steps', command: 'cd /srv${lineEnd}ls$lineEnd$lineEnd');
          final shell = await typing(tester, 'step', snippets: [steps]);
          if (takesPasteAsOne) shell.print('\x1b[?2004h');
          await tester.pump();
          await tester.tap(byKey('suggestion-0'));
          await tester.pumpAndSettle();
          if (!takesPasteAsOne) {
            expect(find.text('Run 2 lines?'), findsOneWidget);
            await tester.tap(byKey('confirmLines'));
            await tester.pumpAndSettle();
          }
          expect(shell.sent, endsWith(takesPasteAsOne ? '\x1b[200~cd /srv\rls\x1b[201~' : 'cd /srv\rls'));
        });
      }
    }

    testWidgets('the variables of a snippet are asked for', (tester) async {
      const restart = SnippetEntry(id: 's', name: 'Restart', command: 'systemctl restart {{unit}}');
      final shell = await typing(tester, 'rest', snippets: [restart]);
      await tester.tap(byKey('suggestion-0'));
      await tester.pumpAndSettle();
      await tester.enterText(byKey('variable-unit'), 'nginx');
      await tester.tap(byKey('runWithVariables'));
      await tester.pumpAndSettle();
      expect(shell.line, 'systemctl restart nginx');
      expect(shell.commands, isEmpty);
    });

    Finder popup() => byKey('suggestionPopup');

    testWidgets('are listed at the cursor on the desktop, and in a bar on a phone', (tester) async {
      final shell = await typing(tester, 'git');
      expect(tester.getTopLeft(popup()).dy, greaterThan(cellAt(tester, 0, 0).dy));
      expect(tester.getTopLeft(popup()).dy, lessThan(cellAt(tester, 0, 2).dy));

      shell.print('${'\r\n' * 60}${shell.prompt}git');
      await tester.pumpAndSettle();
      final row = shell.session.terminal.buffer.absoluteCursorY;
      expect(tester.getBottomLeft(popup()).dy, lessThan(cellAt(tester, 0, row).dy), reason: 'above the last line');

      screenSize(tester, phoneSize);
      await showPanel(tester, shell, phone: true);
      expect(popup(), findsNothing);
      expect(byKey('suggestion-0'), findsOneWidget);
    });

    testWidgets('leave the size of the terminal alone on a phone while typing', (tester) async {
      screenSize(tester, phoneSize);
      final shell = FakeShell();
      await showPanel(tester, shell, phone: true);
      shell.session.history = ['git status', 'git push --tags'];
      final size = tester.getSize(find.byType(TerminalView));
      final seen = <bool>{};
      for (final letter in 'git sx\x7ftatus'.split('')) {
        shell.session.terminal.textInput(letter);
        await tester.pump();
        seen.add(byKey('suggestion-0').evaluate().isNotEmpty);
        expect(tester.getSize(find.byType(TerminalView)), size, reason: 'after ${shell.line}');
        await tester.pump();
        expect(tester.getSize(find.byType(TerminalView)), size, reason: 'after the echo of ${shell.line}');
      }
      expect(seen, {true, false});
    });

    testWidgets('never cover the command that is typed on a phone, also when it wraps', (tester) async {
      screenSize(tester, phoneSize);
      final shell = FakeShell();
      await showPanel(tester, shell, phone: true);
      final long = 'git log ${'a' * 100}';
      shell.session.history = ['$long --stat'];
      shell.session.terminal.textInput('git');
      await tester.pumpAndSettle();
      final bar = byKey('suggestionBar');
      expect(
        tester.getBottomLeft(bar).dy,
        tester.getBottomLeft(find.byType(TerminalView)).dy,
        reason: 'at the bottom while the line is above it',
      );

      shell.session.terminal.textInput('\r');
      shell.print('${'\r\n' * 60}${shell.prompt}');
      await tester.pumpAndSettle();
      shell.session.terminal.textInput(long);
      await tester.pumpAndSettle();
      final buffer = shell.session.terminal.buffer;
      var row = buffer.absoluteCursorY;
      expect(buffer.lines[row].isWrapped, isTrue);
      while (buffer.lines[row].isWrapped) {
        row--;
      }
      final lineHeight = terminalView(tester).renderTerminal.lineHeight;
      void isAboveTheCommand(String reason) => expect(
        tester.getBottomLeft(bar).dy,
        lessThanOrEqualTo(cellAt(tester, 0, row).dy - lineHeight / 2),
        reason: reason,
      );
      isAboveTheCommand('typed');

      shell.print('\x1b[A\x1b[A');
      await tester.pumpAndSettle();
      isAboveTheCommand('the cursor is back in the first row');

      final scroll = tester.widget<TerminalView>(find.byType(TerminalView)).scrollController!;
      for (final reason in ['scrolled by half a row', 'scrolled by a row']) {
        scroll.jumpTo(scroll.offset - lineHeight / 2);
        await tester.pumpAndSettle();
        isAboveTheCommand(reason);
      }
    });

    testWidgets('stay where they opened while the line is typed', (tester) async {
      final shell = await typing(tester, 'gi');
      final left = tester.getTopLeft(popup()).dx;
      for (final letter in 't pus'.split('')) {
        shell.session.terminal.textInput(letter);
        await tester.pump();
        expect(tester.getTopLeft(popup()).dx, left);
        await tester.pump();
        expect(tester.getTopLeft(popup()).dx, left);
      }
    });

    for (final phone in [false, true]) {
      testWidgets('from the server stay until the next letter is echoed, ${phone ? 'phone' : 'desktop'}', (
        tester,
      ) async {
        if (phone) screenSize(tester, phoneSize);
        final server = FakeCommands('tildeck-answer\nnotes\nnotes-old\nnorth\n');
        final shell = FakeShell(ssh: true);
        (shell.session as SshLikeSession)
          ..commandsOn = server
          ..os = HostOs.debian;
        await showPanel(tester, shell, phone: phone);
        shell.session.terminal.textInput('cat n');
        await tester.pumpAndSettle();
        expect(byKey('suggestion-1'), findsOneWidget);

        shell.echoes = false;
        for (final letter in 'otes'.split('')) {
          shell.session.terminal.textInput(letter);
          await tester.pump();
          expect(byKey('suggestion-0'), findsOneWidget, reason: 'before the echo of $letter');
          shell.print(letter);
          await tester.pumpAndSettle();
          expect(byKey('suggestion-0'), findsOneWidget, reason: 'after the echo of $letter');
        }
        expect(server.ran, 1);

        shell.session.terminal.textInput('\x7f\x7f\x7frt');
        await tester.pump();
        expect(byKey('suggestion-0'), findsOneWidget, reason: 'letters are replaced before their echo');

        shell.session.terminal.textInput(' /etc/p');
        await tester.pumpAndSettle();
        expect(server.ran, 1, reason: 'nothing is looked up before the server shows what was typed');
      });
    }

    testWidgets('the arrow keys choose and Enter inserts without running', (tester) async {
      final shell = await typing(tester, 'git');
      shell.forget();
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(shell.sent, isEmpty);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(shell.line, 'git status');
      expect(shell.commands, isEmpty);
      expect(popup(), findsNothing);
      await press(tester, LogicalKeyboardKey.enter);
      expect(shell.commands, ['git status']);
    });

    Future<void> hold(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(key);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.sendKeyRepeatEvent(key);
      }
      await tester.pumpAndSettle();
    }

    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.tab,
      LogicalKeyboardKey.arrowRight,
    ]) {
      testWidgets('a held ${key.keyLabel} only inserts, until it is pressed again', (tester) async {
        final shell = await typing(tester, 'git');
        await press(tester, LogicalKeyboardKey.arrowDown);
        shell.forget();
        await hold(tester, key);
        expect(shell.sent, ' push --tags');
        await tester.sendKeyUpEvent(key);
        await press(tester, key);
        expect(shell.sent, isNot(' push --tags'));
      });
    }

    testWidgets('a held Escape only hides them', (tester) async {
      final shell = await typing(tester, 'git');
      await hold(tester, LogicalKeyboardKey.escape);
      expect(shell.sent, 'git');
    });

    testWidgets('a held Enter does not answer the question about the lines of a snippet', (tester) async {
      const deploy = SnippetEntry(id: 's', name: 'Deploy the site', command: 'cd /srv\ngit pull\n');
      final shell = await typing(tester, 'site', snippets: [deploy]);
      await press(tester, LogicalKeyboardKey.arrowDown);
      await hold(tester, LogicalKeyboardKey.enter);
      expect(shell.commands, isEmpty);
      expect(find.text('Run 2 lines?'), findsOneWidget);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(shell.commands, ['cd /srv']);
    });

    testWidgets('Enter works at once after its release was missed while the terminal was gone', (tester) async {
      final shell = await typing(tester, 'git');
      await press(tester, LogicalKeyboardKey.arrowDown);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.pumpWidget(const SizedBox());
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await showPanel(tester, shell);
      await press(tester, LogicalKeyboardKey.enter);
      expect(shell.commands, ['git push --tags']);
    });

    testWidgets('Enter runs what was typed while nothing is marked', (tester) async {
      final shell = await typing(tester, 'git');
      await press(tester, LogicalKeyboardKey.enter);
      expect(shell.commands, ['git']);
    });

    testWidgets('the arrow keys walk the history of the shell after it was opened', (tester) async {
      final shell = await typing(tester, 'gi');
      shell.forget();
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(shell.sent, '\x1b[A');
      shell.showLine('git pu');
      await tester.pumpAndSettle();
      expect(popup(), findsOneWidget);
      shell.forget();
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(shell.sent, '\x1b[B');
    });

    testWidgets('a click inserts and the typing goes on', (tester) async {
      final shell = await typing(tester, 'git');
      await tester.tap(byKey('suggestion-1'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(shell.line, 'git status');
      await press(tester, LogicalKeyboardKey.enter);
      expect(shell.commands, ['git status']);
    });

    testWidgets('stay as they are while one is being chosen', (tester) async {
      final shell = await typing(tester, 'git');
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowDown);
      shell.session
        ..history = [...shell.session.history, 'git gc', 'git fetch']
        ..rename('web');
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(shell.line, 'git status');
    });

    testWidgets('leave the keys to the shell while the cursor is scrolled out of sight', (tester) async {
      final shell = FakeShell();
      await showPanel(tester, shell);
      shell.print('${'\r\n' * 60}${shell.prompt}');
      shell.session.history = ['git status'];
      shell.session.terminal.textInput('git');
      await tester.pumpAndSettle();
      tester.widget<TerminalView>(find.byType(TerminalView)).scrollController!.jumpTo(0);
      await tester.pumpAndSettle();
      shell.forget();
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(shell.sent, '\x1b[C');
    });

    testWidgets('do not show what is typed where nothing is echoed', (tester) async {
      final shell = FakeShell();
      await showPanel(tester, shell);
      shell
        ..session.history = ['docker ps']
        ..echoes = false
        ..print('\r\nPIN of the card: ');
      await tester.pumpAndSettle();
      shell.session.terminal.textInput('docker');
      await tester.pumpAndSettle();
      expect(popup(), findsNothing);
      shell.print('dock');
      await tester.pumpAndSettle();
      expect(popup(), findsOneWidget, reason: 'a slow echo is enough');
    });

    testWidgets('do not show at a prompt that shows a star for each letter', (tester) async {
      final shell = FakeShell();
      await showPanel(tester, shell);
      shell
        ..session.history = ['docker ps']
        ..echoes = false
        ..print('\r\n[sudo] password for ops: ');
      await tester.pumpAndSettle();
      for (final letter in 'docker'.split('')) {
        shell.session.terminal.textInput(letter);
        await tester.pump();
        expect(popup(), findsNothing);
        shell.print('*');
        await tester.pumpAndSettle();
        expect(popup(), findsNothing);
      }
    });

    testWidgets('come from this session and from what was kept for the host, newest first', (tester) async {
      final shell = FakeShell();
      await showPanel(tester, shell, savedCommands: () => ['uptime -p', 'uptime --since']);
      shell.session.history = ['uptime --help'];
      shell.session.terminal.textInput('uptime -V\r');
      await tester.pumpAndSettle();
      shell.session.terminal.textInput('upt');
      await tester.pumpAndSettle();
      final shown = [
        for (var i = 0; byKey('suggestion-$i').evaluate().isNotEmpty; i++)
          tester.widget<Text>(find.descendant(of: byKey('suggestion-$i'), matching: find.byType(Text))).data,
      ];
      expect(shown, ['uptime -V', 'uptime -p', 'uptime --since', 'uptime --help']);
    });

    testWidgets('never hold what was typed at a password prompt', (tester) async {
      final shell = FakeShell();
      await showPanel(tester, shell);
      final secret = testSecret();
      for (final prompt in ['[sudo] password for ops: ', 'PIN of the card: ']) {
        shell
          ..echoes = false
          ..print('\r\n$prompt');
        await tester.pumpAndSettle();
        shell.session.terminal.textInput(secret);
        await tester.pumpAndSettle();
        expect(popup(), findsNothing);
        shell.session.terminal.textInput('\r');
        shell
          ..echoes = true
          ..print('\r\nwelcome\r\n${shell.prompt}');
        await tester.pumpAndSettle();
        shell.session.terminal.textInput(secret.substring(0, 6));
        await tester.pumpAndSettle();
        expect(popup(), findsNothing);
        shell.session.terminal.textInput('\r');
        await tester.pumpAndSettle();
      }
      expect(shell.session.commands.any((command) => command.contains(secret)), isFalse);
    });

    testWidgets('are paused and resumed for the session from the menu', (tester) async {
      final shell = await typing(tester, 'git');
      Future<void> choose(String label) async {
        await tester.tap(byKey('terminalMenu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await choose('Pause suggestions');
      expect(popup(), findsNothing);
      shell.session.terminal.textInput(' s');
      await tester.pumpAndSettle();
      expect(popup(), findsNothing);
      await choose('Resume suggestions');
      expect(popup(), findsOneWidget);
    });

    testWidgets('complete the options of common commands', (tester) async {
      final shell = FakeShell();
      await showPanel(tester, shell);
      shell.session.terminal.textInput('git commit --am');
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(shell.line, 'git commit --amend');
    });

    testWidgets('follow the setting in an open session', (tester) async {
      final shell = await typing(tester, 'git');
      expect(byKey('suggestion-0'), findsOneWidget);
      await showPanel(tester, shell, options: const TerminalOptions(autocomplete: false));
      expect(byKey('suggestion-0'), findsNothing);
      await showPanel(tester, shell);
      expect(byKey('suggestion-0'), findsOneWidget);
    });
  });

  testWidgets('highlighted words follow the setting in an open session', (tester) async {
    final shell = FakeShell();
    await showPanel(tester, shell);
    shell.print('kaput error\r\n');
    await tester.pump(const Duration(milliseconds: 200));
    Iterable<CellOffset> marked() => shell.session.controller.highlights.map((h) => h.range!.begin);
    expect(marked(), [const CellOffset(17, 0)]);
    await showPanel(
      tester,
      shell,
      options: const TerminalOptions(keywords: KeywordRules(errors: ['kaput'])),
    );
    expect(marked(), [const CellOffset(11, 0)]);
    await showPanel(tester, shell, options: const TerminalOptions(keywords: null));
    expect(marked(), isEmpty);
  });

  group('saved passwords', () {
    final own = testSecret(), root = testSecret();
    final identities = [
      const IdentityEntry(id: 'a', name: 'With a key', username: 'x'),
      IdentityEntry(id: 'b', name: 'Database root', username: 'root', password: root),
    ];

    testWidgets('are offered at a prompt, also with suggestions off, and typed only there', (tester) async {
      final shell = FakeShell(password: own);
      await showPanel(tester, shell, options: const TerminalOptions(autocomplete: false), identities: identities);
      expect(byKey('fillPassword'), findsNothing);
      shell
        ..echoes = false
        ..print('\r\n[sudo] password for ops: ');
      await tester.pumpAndSettle();
      expect(find.text('Fill saved password'), findsOneWidget);
      expect(find.text('Password of Database root'), findsOneWidget);
      expect(find.textContaining('With a key'), findsNothing);
      await tester.tap(find.text('Password of Database root'));
      await tester.pumpAndSettle();
      expect(shell.sent == '$root\r', isTrue);
      expect(byKey('fillPassword'), findsNothing);
      shell.session.fillPassword();
      expect(shell.sent == '$root\r', isTrue, reason: 'once per prompt');
    });

    testWidgets('are offered after the Enter of the number pad in a shell with enhanced keys', (tester) async {
      final shell = FakeShell(password: own)..echoes = false;
      await showPanel(tester, shell);
      shell.print('\x1b[>5usudo id');
      await tester.pump();
      shell.session.terminal.textInput('sudo id');
      await press(tester, LogicalKeyboardKey.numpadEnter);
      expect(shell.sent, 'sudo id\x1b[57414u');
      shell.print('\x1b[<u\r\n[sudo] password for ops: ');
      await tester.pumpAndSettle();
      expect(byKey('fillPassword'), findsOneWidget);
    });

    testWidgets('are not offered where typing shows', (tester) async {
      final shell = FakeShell(password: own);
      await showPanel(tester, shell);
      shell.session.terminal.textInput('echo password:');
      await tester.pumpAndSettle();
      expect(byKey('fillPassword'), findsNothing);
      shell.session.fillPassword();
      expect(shell.sent.contains(own), isFalse);

      shell.session.terminal.textInput('\r');
      shell.print('\x1b[?1049h');
      await tester.pumpAndSettle();
      shell.session.terminal.textInput('password:');
      await tester.pumpAndSettle();
      expect(byKey('fillPassword'), findsNothing, reason: 'typed in an editor');
      shell.session.terminal.textInput('\r');
      shell.print('\r\x1b[K[sudo] password for ops: ');
      await tester.pumpAndSettle();
      expect(byKey('fillPassword'), findsOneWidget, reason: 'a prompt inside tmux');
    });

    testWidgets('typed by hand are never kept among the commands', (tester) async {
      final typed = testSecret();
      final shell = FakeShell();
      await showPanel(tester, shell);
      shell
        ..echoes = false
        ..print('\r\nPIN code please> ');
      await tester.pumpAndSettle();
      shell.session.terminal.textInput(typed);
      shell.session.terminal.textInput('\r');
      expect(shell.session.commands.isEmpty, isTrue, reason: 'nothing of it showed on the screen');
    });
  });
}
