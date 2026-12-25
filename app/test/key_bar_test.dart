import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/key_bar_layout.dart';
import 'package:tildeck/terminal/sticky_modifiers.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart' show TerminalView;

import 'fake_shell.dart';
import 'test_secrets.dart';

void main() {
  Finder byKey(String key) => find.byKey(ValueKey(key));

  test('a held modifier serves one key, and a second tap right after it locks it', () {
    var time = DateTime(2026);
    withClock(Clock(() => time), () {
      final held = StickyModifiers();
      expect(held.applyTo('c'), 'c');
      held.tapCtrl();
      expect(held.applyTo('paste me'), 'paste me', reason: 'only a single character is a key');
      expect(held.applyTo('c'), '\x03');
      expect(held.applyTo('c'), 'c');

      held
        ..tapCtrl()
        ..tapCtrl();
      expect(held.ctrl, Latch.locked);
      expect([held.applyTo('a'), held.applyTo('[')], ['\x01', '\x1b']);
      held.tapCtrl();
      expect(held.ctrl, Latch.off);

      held.tapCtrl();
      time = time.add(const Duration(seconds: 2));
      held.tapCtrl();
      expect(held.ctrl, Latch.off, reason: 'a slow second tap lets go');

      held.tapAlt();
      expect(held.applyTo('b'), '\x1bb');
    });
  });

  test('a held modifier on a Hebrew keyboard uses the letter printed on the same key', () {
    const lettersOnKeysACVZ = ['\u05e9', '\u05d1', '\u05d4', '\u05d6'];
    final held = StickyModifiers()
      ..tapCtrl()
      ..tapCtrl();
    expect(lettersOnKeysACVZ.map(held.applyTo), ['\x01', '\x03', '\x16', '\x1a']);
    held
      ..release()
      ..tapAlt();
    expect(held.applyTo('\u05e0'), '\x1bb');
    expect(held.applyTo('\u05e0'), '\u05e0');
  });

  test('stored key groups keep their order, and what this version does not know is left out', () {
    final layout = KeyBarLayout.fromJson([
      {'id': 'arrows', 'shown': false},
      {
        'id': 'mine',
        'name': 'tmux',
        'keys': ['ctrl+b', 'text:tmux attach', 'hologram', 7],
      },
      {'id': 'from-the-future', 'shown': true},
      'junk',
      {'id': 'basic'},
    ]);
    expect(layout.groups.map((g) => g.id).take(3), ['arrows', 'mine', 'basic']);
    expect(layout.groups.map((g) => g.id), containsAll(KeyBarLayout.standard.groups.map((g) => g.id)));
    expect(layout.groups[1].keys, ['ctrl+b', 'text:tmux attach']);
    expect(layout.shown.map((g) => g.id), isNot(contains('arrows')));
    expect(KeyBarLayout.fromJson(layout.toJson()).toJson(), layout.toJson());
    expect(KeyBarLayout.fromJson(const []).toJson(), KeyBarLayout.standard.toJson());

    final prefs = PreferencesEntry(keyBar: layout.toJson(), gestureArrows: false);
    final synced = PreferencesEntry.fromJson(prefs.id, prefs.dataJson());
    expect(TerminalOptions.of(synced).keyBar!.toJson(), layout.toJson());
    expect(TerminalOptions.of(synced).gestureArrows, isFalse);
  });

  test('every key of the bar and the keypad can be shown', () {
    final ids = [
      for (final group in KeyBarLayout.standard.groups) ...group.keys,
      ...Keypad.keys.expand((row) => row),
      ...Keypad.control.expand((row) => row),
      ...Keypad.symbols.expand((row) => row),
    ];
    expect([
      for (final id in ids)
        if (BarKey.parse(id) == null) id,
    ], isEmpty);
  });

  Future<FakeShell> phone(WidgetTester tester, {TerminalOptions options = const TerminalOptions()}) async {
    screenSize(tester, phoneSize);
    final shell = FakeShell()..echoes = false;
    await showPanel(tester, shell, phone: true, options: options);
    return shell;
  }

  testWidgets('the bar types its keys, with Ctrl and Alt held or locked', (tester) async {
    final shell = await phone(tester);
    Future<void> tap(String key) async {
      await tester.tap(byKey('key-$key'));
      await tester.pump(const Duration(milliseconds: 20));
    }

    await tap('esc');
    await tap('tab');
    expect(shell.sent, '\x1b\t');
    shell.forget();

    await tap('ctrl');
    shell.session.terminal.textInput('c');
    shell.session.terminal.textInput('c');
    expect(shell.sent, '\x03c');
    shell.forget();

    await tap('alt');
    await tap('alt');
    shell.session.terminal.textInput('b');
    shell.session.terminal.textInput('f');
    expect(shell.sent, '\x1bb\x1bf');
    await tap('alt');
    expect(shell.session.modifiers.alt, Latch.off);
  });

  testWidgets('an arrow repeats while it is held', (tester) async {
    final shell = await phone(tester);
    await tester.ensureVisible(byKey('key-left'));
    await tester.pump();
    final finger = await tester.startGesture(tester.getCenter(byKey('key-left')));
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    await finger.up();
    final sent = '\x1b[D'.allMatches(shell.sent).length;
    expect(sent, greaterThanOrEqualTo(5));
    await tester.pump(const Duration(seconds: 1));
    expect('\x1b[D'.allMatches(shell.sent).length, sent, reason: 'it stops when let go');
  });

  testWidgets('a finger that holds an arrow of the bar and slides sends the arrows of its direction', (tester) async {
    Future<int> slidFor(ArrowSpeed speed) async {
      final shell = await phone(tester, options: TerminalOptions(arrowSpeed: speed));
      await tester.ensureVisible(byKey('key-left'));
      await tester.pump();
      final finger = await tester.startGesture(tester.getCenter(byKey('key-left')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(shell.sent, startsWith('\x1b[D'));
      shell.forget();
      await finger.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 700));
      await finger.up();
      final sent = shell.sent;
      await tester.pump(const Duration(seconds: 1));
      expect(shell.sent, sent, reason: 'nothing after the finger is lifted');
      expect(sent.replaceAll('\x1b[A', ''), isEmpty);
      return sent.length;
    }

    expect(await slidFor(ArrowSpeed.fast), greaterThan(await slidFor(ArrowSpeed.slow) * 2));
  });

  testWidgets('the keypad takes the place of the keyboard and types every kind of key', (tester) async {
    final shell = await phone(tester);
    await tester.tap(byKey('keypadToggle'));
    await tester.pumpAndSettle();
    for (final key in ['f5', 'home', 'pgup', 'insert', 'delete', 'shift+tab']) {
      await tester.tap(byKey('pad-$key'));
      await tester.pump();
    }
    expect(shell.sent, '\x1b[15~\x1b[H\x1b[5~\x1b[2~\x1b[3~\x1b[Z');
    shell.forget();
    await tester.tap(byKey('keypad-control'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('pad-ctrl+x'));
    await tester.tap(byKey('pad-ctrl+space'));
    await tester.tap(byKey('keypad-symbols'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('pad-text:{'));
    await tester.pump();
    expect(shell.sent, '\x18\x00{');

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(byKey('keypad'), findsNothing, reason: 'the keyboard came back');
    expect(byKey('keyBar'), findsOneWidget);
  });

  testWidgets('the bar shows the chosen groups, and hides while a hardware keyboard is used', (tester) async {
    final shell = await phone(
      tester,
      options: TerminalOptions(
        keyBar: KeyBarLayout.fromJson([
          {'id': 'basic', 'shown': false},
          {
            'id': 'mine',
            'name': 'tmux',
            'keys': ['ctrl+b', 'text:tmux attach'],
          },
        ]),
      ),
    );
    expect(byKey('key-esc'), findsNothing);
    await tester.tap(byKey('key-ctrl+b'));
    await tester.tap(byKey('key-text:tmux attach'));
    await tester.pump();
    expect(shell.sent, '\x02tmux attach');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(byKey('keyBar'), findsNothing);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(byKey('keyBar'), findsOneWidget, reason: 'the keyboard on the screen is back');
  });

  group('touch', () {
    testWidgets('a long press selects a word, its handles change the selection, and the menu copies it', (
      tester,
    ) async {
      final clipboard = FakeClipboard(tester);
      final shell = await phone(tester);
      shell.print('\r\nalpha beta gamma\r\n');
      await tester.pump();
      await tester.longPressAt(cellAt(tester, 7, 1));
      await tester.pumpAndSettle();
      expect(shell.session.selectedText, 'beta');

      final cell = cellAt(tester, 1, 1) - cellAt(tester, 0, 1);
      await tester.drag(byKey('selectionEnd'), cell * 6, touchSlopX: 0, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(shell.session.selectedText, 'beta gamma');
      await tester.drag(byKey('selectionStart'), cell * -6, touchSlopX: 0, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(shell.session.selectedText, 'alpha beta gamma');

      await tester.tap(byKey('touch-copy'));
      await tester.pumpAndSettle();
      expect(clipboard.copied, ['alpha beta gamma']);
      expect(byKey('touch-copy'), findsNothing);
    });

    testWidgets('text of a closed session is selected and copied too', (tester) async {
      final clipboard = FakeClipboard(tester);
      final shell = await phone(tester);
      shell.print('\r\nlast words\r\n');
      await tester.pump();
      shell.session.disconnect();
      await tester.pumpAndSettle();
      expect(shell.session.state, SessionState.closed);
      await tester.longPressAt(cellAt(tester, 1, 1));
      await tester.pumpAndSettle();
      expect(byKey('touch-paste'), findsNothing);
      await tester.tap(byKey('touch-copy'));
      await tester.pumpAndSettle();
      expect(clipboard.copied, ['last']);
    });

    testWidgets('gestures send arrows, Tab and pages, and each can be turned off', (tester) async {
      final shell = await phone(tester);
      Future<void> holdAndDrag() async {
        final finger = await tester.startGesture(const Offset(150, 300));
        await tester.pump(const Duration(milliseconds: 600));
        await finger.moveBy(const Offset(0, -30));
        await tester.pump(const Duration(milliseconds: 20));
        await finger.up();
        await tester.pumpAndSettle();
      }

      Future<void> doubleTap() async {
        await tester.tapAt(const Offset(150, 300));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(const Offset(150, 300));
        await tester.pumpAndSettle();
      }

      Future<void> twoFingers() async {
        final one = await tester.startGesture(const Offset(100, 300), pointer: 11);
        final two = await tester.startGesture(const Offset(200, 300), pointer: 12);
        for (var i = 0; i < 6; i++) {
          await one.moveBy(const Offset(0, -20));
          await two.moveBy(const Offset(0, -20));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await one.up();
        await two.up();
        await tester.pumpAndSettle();
      }

      await holdAndDrag();
      expect(shell.sent, '\x1b[A');
      shell.forget();
      await doubleTap();
      expect(shell.sent, '\t');
      shell.forget();
      await twoFingers();
      expect(shell.sent, contains('\x1b[6~'));

      shell.forget();
      await showPanel(
        tester,
        shell,
        phone: true,
        options: const TerminalOptions(gestureArrows: false, gestureDoubleTapTab: false, gestureTwoFingers: false),
      );
      await holdAndDrag();
      await doubleTap();
      await twoFingers();
      expect(shell.sent, isEmpty);
    });

    testWidgets('three fingers down and up paste, and a drag of three does not', (tester) async {
      FakeClipboard(tester).text = 'uptime';
      final shell = await phone(tester);
      Future<void> threeFingers({double drag = 0}) async {
        final fingers = [
          for (var i = 0; i < 3; i++) await tester.startGesture(Offset(100.0 + 50 * i, 300), pointer: 20 + i),
        ];
        await tester.pump(const Duration(milliseconds: 50));
        for (final finger in fingers) {
          for (var moved = 0.0; moved < drag; moved += 20) {
            await finger.moveBy(const Offset(0, 20));
          }
          await finger.up();
        }
        await tester.pumpAndSettle();
      }

      await threeFingers();
      expect(shell.sent, 'uptime');
      shell.forget();
      await threeFingers(drag: 100);
      expect(shell.sent, isEmpty);
      await showPanel(tester, shell, phone: true, options: const TerminalOptions(gestureThreeFingers: false));
      await threeFingers();
      expect(shell.sent, isEmpty);
    });

    testWidgets('a pinch changes the text size of this session', (tester) async {
      final shell = await phone(tester);
      final one = await tester.startGesture(const Offset(150, 300), pointer: 11);
      final two = await tester.startGesture(const Offset(210, 300), pointer: 12);
      for (var i = 0; i < 10; i++) {
        await one.moveBy(const Offset(-3, 0));
        await two.moveBy(const Offset(3, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await one.up();
      await two.up();
      await tester.pump(const Duration(seconds: 1));
      expect(shell.session.textSize.value, greaterThan(16));
      expect(shell.sent, isEmpty);
    });
  });

  testWidgets('the volume buttons type the keys chosen for them, and are left alone without one', (tester) async {
    final shell = await phone(
      tester,
      options: TerminalOptions.of(const PreferencesEntry(volumeUpKey: 'ctrl', volumeDownKey: 'up')),
    );
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.audioVolumeDown), isTrue);
    expect(await tester.sendKeyRepeatEvent(LogicalKeyboardKey.audioVolumeDown), isTrue);
    expect(await tester.sendKeyUpEvent(LogicalKeyboardKey.audioVolumeDown), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp);
    shell.session.terminal.textInput('c');
    expect(shell.sent, '\x1b[A\x1b[A\x03');

    await showPanel(tester, shell, phone: true, options: TerminalOptions.of(const PreferencesEntry(volumeUpKey: '')));
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp), isFalse);
  });

  testWidgets('a volume button runs the action or types the text chosen for it', (tester) async {
    FakeClipboard(tester).text = 'uptime';
    final shell = await phone(
      tester,
      options: TerminalOptions.of(const PreferencesEntry(volumeUpKey: 'action:paste', volumeDownKey: 'text:tmux ls')),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
    expect(shell.sent, 'uptimetmux ls');
  });

  testWidgets(
    'shaking the phone types the key chosen for it, only in the terminal that has the keyboard',
    (tester) async {
      MockStreamHandlerEventSink? sensor;
      tester.binding.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel('tildeck/shake'),
        MockStreamHandler.inline(
          onListen: (_, events) {
            sensor = events;
          },
          onCancel: (_) => sensor = null,
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 10));
        }
      }

      final shell = await phone(tester);
      await settle();
      expect(sensor, isNull, reason: 'off by default');
      await showPanel(tester, shell, phone: true, options: TerminalOptions.of(const PreferencesEntry(shakeKey: 'tab')));
      await settle();
      sensor!.success(null);
      await settle();
      expect(shell.sent, '\t');

      FocusManager.instance.primaryFocus!.unfocus();
      await settle();
      expect(sensor, isNull);
      await tester.tap(find.byType(TerminalView));
      await settle();
      expect(sensor, isNotNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await settle();
      expect(sensor, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle();
      expect(sensor, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
      expect(sensor, isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('with a hardware keyboard, files and saved passwords are in the menu of a long press', (tester) async {
    screenSize(tester, phoneSize);
    var attached = 0;
    final shell = FakeShell(password: testSecret());
    await showPanel(tester, shell, phone: true, onAttach: () => attached++);
    Future<void> holdOnTerminal() async {
      await tester.longPressAt(cellAt(tester, 2, 0));
      await tester.pumpAndSettle();
    }

    await holdOnTerminal();
    expect(byKey('touch-attach'), findsNothing, reason: 'the key bar has them');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, physicalKey: PhysicalKeyboardKey.keyA);
    await tester.pumpAndSettle();
    await holdOnTerminal();
    Future<void> choose(String key) async {
      if (byKey(key).hitTestable().evaluate().isEmpty) {
        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();
      }
      await tester.tap(byKey(key));
      await tester.pumpAndSettle();
    }

    await choose('touch-attach');
    expect(attached, 1);
    await choose('touch-password');
    expect(byKey('savedPassword-0'), findsOneWidget);
  });

  testWidgets('the menu of the terminal offers files and saved passwords only while connected', (tester) async {
    screenSize(tester, const Size(1000, 700));
    final shell = FakeShell(password: testSecret());
    await showPanel(tester, shell, onAttach: () {});
    Future<void> openMenu() async {
      await tester.tap(byKey('terminalMenu'));
      await tester.pumpAndSettle();
    }

    await openMenu();
    expect(byKey('terminal-attach'), findsOneWidget);
    expect(byKey('terminal-password'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    shell.session.disconnect();
    await tester.pumpAndSettle();
    await openMenu();
    expect(byKey('terminal-attach'), findsNothing);
    expect(byKey('terminal-password'), findsNothing);
  });

  testWidgets('a held key is let go when the connection ends', (tester) async {
    final shell = await phone(tester);
    final modifiers = shell.session.modifiers;
    await tester.tap(byKey('key-ctrl'));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.tap(byKey('key-ctrl'));
    await tester.pump();
    expect(modifiers.ctrl, Latch.locked);
    shell.session.disconnect();
    await tester.pump();
    expect(modifiers.ctrl, Latch.off);
  });
}
