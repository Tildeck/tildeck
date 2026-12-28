import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/shortcuts.dart';

const _ctrl = LogicalKeyboardKey.controlLeft;
const _shift = LogicalKeyboardKey.shiftLeft;
const _alt = LogicalKeyboardKey.altLeft;
const _altGr = LogicalKeyboardKey.altRight;

void main() {
  Future<AppCommand?> press(
    WidgetTester tester,
    List<LogicalKeyboardKey> held,
    LogicalKeyboardKey key, {
    AppShortcuts shortcuts = const AppShortcuts(),
    String? character,
    String platform = 'windows',
  }) async {
    AppCommand? found;
    bool listen(KeyEvent event) {
      if (event is KeyDownEvent) found = shortcuts.commandFor(event);
      return false;
    }

    for (final modifier in held) {
      await tester.sendKeyDownEvent(modifier, platform: platform);
    }
    HardwareKeyboard.instance.addHandler(listen);
    await tester.sendKeyDownEvent(key, platform: platform, character: character);
    HardwareKeyboard.instance.removeHandler(listen);
    await tester.sendKeyUpEvent(key, platform: platform);
    for (final modifier in held.reversed) {
      await tester.sendKeyUpEvent(modifier, platform: platform);
    }
    return found;
  }

  test('no two commands start with the same keys', () {
    const shortcuts = AppShortcuts();
    for (final command in AppCommand.values) {
      expect(shortcuts.othersUsing(command.usual, besides: command), isEmpty, reason: command.name);
      expect(shortcuts.of(command), command.usual, reason: command.name);
    }
  });

  test('of the keys that programs in the terminal use, only the known ones are taken', () {
    expect(
      {
        for (final command in AppCommand.values)
          for (final chord in command.usual)
            if (chord.isUsedByPrograms) chord.label,
      },
      {'Ctrl+,', 'Ctrl+=', 'Ctrl+-', 'Ctrl+0', 'Ctrl+Ins'},
    );
  });

  testWidgets('a letter is found by its key when the keyboard types Hebrew', (tester) async {
    for (final platform in ['windows', 'android']) {
      expect(
        await press(tester, [_ctrl, _shift], LogicalKeyboardKey.keyT, character: '\u05d0', platform: platform),
        AppCommand.newConnection,
        reason: platform,
      );
    }
  });

  testWidgets('AltGr types a character, and never runs a command', (tester) async {
    const taken = AppShortcuts();
    final withAlt = taken.change(AppCommand.lock, const [KeyChord.ctrlAlt(LogicalKeyboardKey.keyQ)]);
    expect(await press(tester, [_ctrl, _alt], LogicalKeyboardKey.keyQ, shortcuts: withAlt), AppCommand.lock);
    expect(await press(tester, [_ctrl, _altGr], LogicalKeyboardKey.keyQ, shortcuts: withAlt), isNull);
    expect(await press(tester, [_ctrl, _altGr], LogicalKeyboardKey.digit2), isNull);
    expect(await press(tester, [_ctrl, _alt], LogicalKeyboardKey.digit2), AppCommand.goToTab);
  });

  testWidgets('keys that are only typed are never a command', (tester) async {
    expect(await press(tester, [], LogicalKeyboardKey.keyT), isNull);
    expect(await press(tester, [_shift], LogicalKeyboardKey.keyT), isNull);
    expect(await press(tester, [_ctrl], LogicalKeyboardKey.slash), isNull);
    expect(await press(tester, [_shift], LogicalKeyboardKey.pageUp), AppCommand.pageUp);
    expect(await press(tester, [_ctrl], LogicalKeyboardKey.numpadAdd), AppCommand.largerText);
  });

  test('keys taken by a command are lost by the one that had them, until it is changed back', () {
    const closeKeys = KeyChord.ctrlShift(LogicalKeyboardKey.keyW);
    final taken = const AppShortcuts().change(AppCommand.lock, const [closeKeys]);
    expect(taken.of(AppCommand.lock), [closeKeys]);
    expect(taken.of(AppCommand.closeTab), isEmpty);
    expect(taken.isUsual(AppCommand.closeTab), isFalse);
    expect(taken.othersUsing(const [closeKeys], besides: AppCommand.closeTab), {AppCommand.lock});

    expect(taken.change(AppCommand.lock, AppCommand.lock.usual), const AppShortcuts());

    final backAtClose = taken.change(AppCommand.closeTab, AppCommand.closeTab.usual);
    expect(backAtClose.of(AppCommand.closeTab), [closeKeys]);
    expect(backAtClose.of(AppCommand.lock), isEmpty);
  });

  test('one of two keys of a command can be taken, and a digit takes the keys of all tabs', () {
    final insert = const AppShortcuts().change(AppCommand.lock, const [
      KeyChord(LogicalKeyboardKey.insert, shift: true),
    ]);
    expect(insert.of(AppCommand.paste), const [KeyChord.ctrlShift(LogicalKeyboardKey.keyV)]);
    final digit = const AppShortcuts().change(AppCommand.lock, const [KeyChord.ctrlAlt(LogicalKeyboardKey.digit5)]);
    expect(digit.of(AppCommand.goToTab), isEmpty);
  });

  test('changes survive a restart, and wrong or unknown ones are left out', () {
    final changed = const AppShortcuts()
        .change(AppCommand.keyboardShortcuts, const [KeyChord(LogicalKeyboardKey.slash, ctrl: true)])
        .change(AppCommand.lock, const [KeyChord(LogicalKeyboardKey.f9)])
        .change(AppCommand.find, const []);
    expect(AppShortcuts.fromJson(changed.toJson()), changed);
    expect(changed.toJson()['find'], isEmpty);
    expect(AppShortcuts.fromJson('all'), const AppShortcuts());
    expect(
      AppShortcuts.fromJson({
        'fromTheFuture': ['Ctrl+97'],
        'lock': 7,
        'find': ['Ctrl+zebra', 'Shift+97', '97', 3],
      }).of(AppCommand.find),
      isEmpty,
    );
  });

  test('the same changes are saved the same way, whatever their order', () {
    AppShortcuts without(Iterable<AppCommand> commands) =>
        commands.fold(const AppShortcuts(), (shortcuts, command) => shortcuts.change(command, const []));
    expect(without(AppCommand.values.reversed).toJson().keys, orderedEquals(without(AppCommand.values).toJson().keys));
  });
}
