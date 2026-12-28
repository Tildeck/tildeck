import 'package:flutter/foundation.dart' show immutable, listEquals;
import 'package:flutter/services.dart';

@immutable
class KeyChord {
  const KeyChord(this.key, {this.ctrl = false, this.shift = false, this.alt = false});
  const KeyChord.ctrlShift(this.key) : ctrl = true, shift = true, alt = false;
  const KeyChord.ctrlAlt(this.key) : ctrl = true, shift = false, alt = true;

  final LogicalKeyboardKey key;
  final bool ctrl;
  final bool shift;
  final bool alt;

  static final _sameKeys = {
    LogicalKeyboardKey.add: LogicalKeyboardKey.equal,
    LogicalKeyboardKey.numpadAdd: LogicalKeyboardKey.equal,
    LogicalKeyboardKey.numpadSubtract: LogicalKeyboardKey.minus,
    LogicalKeyboardKey.numpadEnter: LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpad0: LogicalKeyboardKey.digit0,
  };

  static final _names = {
    LogicalKeyboardKey.arrowLeft: '\u2190',
    LogicalKeyboardKey.arrowUp: '\u2191',
    LogicalKeyboardKey.arrowRight: '\u2192',
    LogicalKeyboardKey.arrowDown: '\u2193',
    LogicalKeyboardKey.pageUp: 'PgUp',
    LogicalKeyboardKey.pageDown: 'PgDn',
    LogicalKeyboardKey.insert: 'Ins',
    LogicalKeyboardKey.delete: 'Del',
    LogicalKeyboardKey.space: 'Space',
  };

  static final _functionKeys = {
    LogicalKeyboardKey.f1,
    LogicalKeyboardKey.f2,
    LogicalKeyboardKey.f3,
    LogicalKeyboardKey.f4,
    LogicalKeyboardKey.f5,
    LogicalKeyboardKey.f6,
    LogicalKeyboardKey.f7,
    LogicalKeyboardKey.f8,
    LogicalKeyboardKey.f9,
    LogicalKeyboardKey.f10,
    LogicalKeyboardKey.f11,
    LogicalKeyboardKey.f12,
  };

  static final _shiftedKeys = {
    LogicalKeyboardKey.insert,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
    LogicalKeyboardKey.home,
    LogicalKeyboardKey.end,
  };

  static final _modifiers = {
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.altGraph,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
    LogicalKeyboardKey.numLock,
    LogicalKeyboardKey.scrollLock,
    LogicalKeyboardKey.fn,
  };

  static bool isModifier(KeyEvent event) => _modifiers.contains(event.logicalKey);

  static bool movesThroughForm(KeyEvent event) => const [
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
  ].contains(event.logicalKey);

  static KeyChord? pressed(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final typesWithAltGr = keyboard.isLogicalKeyPressed(LogicalKeyboardKey.altRight);
    if (typesWithAltGr || keyboard.isMetaPressed || isModifier(event)) return null;
    final chord = KeyChord(
      _sameKeys[event.logicalKey] ?? event.logicalKey,
      ctrl: keyboard.isControlPressed,
      shift: keyboard.isShiftPressed,
      alt: keyboard.isAltPressed,
    );
    return chord._canBeShortcut ? chord : null;
  }

  bool get _canBeShortcut {
    final closesTheWindow = alt && !ctrl && key == LogicalKeyboardKey.f4;
    final hasNoName = LogicalKeyboardKey.findKeyByKeyId(key.keyId) == null;
    if (closesTheWindow || hasNoName) return false;
    return ctrl || alt || _functionKeys.contains(key) || (shift && _shiftedKeys.contains(key));
  }

  bool get isUsedByPrograms {
    if (ctrl && (shift || alt)) return false;
    if (_functionKeys.contains(key) || alt) return true;
    return ctrl && key != LogicalKeyboardKey.tab;
  }

  KeyChord withKey(LogicalKeyboardKey other) => KeyChord(other, ctrl: ctrl, shift: shift, alt: alt);

  String _label(String key) => [if (ctrl) 'Ctrl', if (alt) 'Alt', if (shift) 'Shift', key].join('+');

  String get label => _label(_names[key] ?? key.keyLabel);

  @override
  bool operator ==(Object other) =>
      other is KeyChord && other.key == key && other.ctrl == ctrl && other.shift == shift && other.alt == alt;

  @override
  int get hashCode => Object.hash(key, ctrl, shift, alt);

  String toJson() => _label('${key.keyId}');

  static KeyChord? fromJson(Object? json) {
    if (json is! String) return null;
    final parts = json.split('+');
    final key = LogicalKeyboardKey.findKeyByKeyId(int.tryParse(parts.last) ?? -1);
    if (key == null) return null;
    final chord = KeyChord(
      key,
      ctrl: parts.contains('Ctrl'),
      shift: parts.contains('Shift'),
      alt: parts.contains('Alt'),
    );
    return chord._canBeShortcut ? chord : null;
  }
}

enum CommandGroup { general, tabs, split, terminal }

enum AppCommand {
  commandPalette(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyP)]),
  switchTab(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyJ)]),
  newConnection(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyT)]),
  localTerminal(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyN)]),
  serialConnection(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyU)]),
  settings(CommandGroup.general, [KeyChord(LogicalKeyboardKey.comma, ctrl: true)]),
  keyboardShortcuts(CommandGroup.general, []),
  toggleSidebar(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyY)]),
  lock(CommandGroup.general, [KeyChord.ctrlShift(LogicalKeyboardKey.keyL)]),

  nextTab(CommandGroup.tabs, [KeyChord(LogicalKeyboardKey.tab, ctrl: true)]),
  previousTab(CommandGroup.tabs, [KeyChord.ctrlShift(LogicalKeyboardKey.tab)]),
  moveTabBack(CommandGroup.tabs, []),
  moveTabForward(CommandGroup.tabs, []),
  goToTab(CommandGroup.tabs, [KeyChord.ctrlAlt(LogicalKeyboardKey.digit1)]),
  closeTab(CommandGroup.tabs, [KeyChord.ctrlShift(LogicalKeyboardKey.keyW)]),
  duplicateTab(CommandGroup.tabs, []),
  renameTab(CommandGroup.tabs, []),
  reconnect(CommandGroup.tabs, []),
  files(CommandGroup.tabs, [KeyChord.ctrlShift(LogicalKeyboardKey.keyO)]),

  splitBeside(CommandGroup.split, [KeyChord.ctrlShift(LogicalKeyboardKey.keyD)]),
  splitBelow(CommandGroup.split, [KeyChord.ctrlShift(LogicalKeyboardKey.keyE)]),
  paneLeft(CommandGroup.split, [KeyChord.ctrlAlt(LogicalKeyboardKey.arrowLeft)]),
  paneRight(CommandGroup.split, [KeyChord.ctrlAlt(LogicalKeyboardKey.arrowRight)]),
  paneAbove(CommandGroup.split, [KeyChord.ctrlAlt(LogicalKeyboardKey.arrowUp)]),
  paneBelow(CommandGroup.split, [KeyChord.ctrlAlt(LogicalKeyboardKey.arrowDown)]),
  paneLarge(CommandGroup.split, [KeyChord.ctrlShift(LogicalKeyboardKey.keyM)]),
  paneGrow(CommandGroup.split, []),
  paneShrink(CommandGroup.split, []),
  broadcast(CommandGroup.split, [KeyChord.ctrlShift(LogicalKeyboardKey.keyB)]),
  saveWorkspace(CommandGroup.split, [KeyChord.ctrlShift(LogicalKeyboardKey.keyG)]),

  snippets(CommandGroup.terminal, [KeyChord.ctrlShift(LogicalKeyboardKey.keyS)]),
  commandHistory(CommandGroup.terminal, [KeyChord.ctrlShift(LogicalKeyboardKey.keyH)]),
  appearance(CommandGroup.terminal, []),
  copy(CommandGroup.terminal, [
    KeyChord.ctrlShift(LogicalKeyboardKey.keyC),
    KeyChord(LogicalKeyboardKey.insert, ctrl: true),
  ]),
  paste(CommandGroup.terminal, [
    KeyChord.ctrlShift(LogicalKeyboardKey.keyV),
    KeyChord(LogicalKeyboardKey.insert, shift: true),
  ]),
  find(CommandGroup.terminal, [KeyChord.ctrlShift(LogicalKeyboardKey.keyF)]),
  clear(CommandGroup.terminal, [KeyChord.ctrlShift(LogicalKeyboardKey.keyK)]),
  largerText(CommandGroup.terminal, [
    KeyChord(LogicalKeyboardKey.equal, ctrl: true),
    KeyChord.ctrlShift(LogicalKeyboardKey.equal),
  ]),
  smallerText(CommandGroup.terminal, [KeyChord(LogicalKeyboardKey.minus, ctrl: true)]),
  usualText(CommandGroup.terminal, [KeyChord(LogicalKeyboardKey.digit0, ctrl: true)]),
  pageUp(CommandGroup.terminal, [KeyChord(LogicalKeyboardKey.pageUp, shift: true)]),
  pageDown(CommandGroup.terminal, [KeyChord(LogicalKeyboardKey.pageDown, shift: true)]),
  toStart(CommandGroup.terminal, [KeyChord(LogicalKeyboardKey.home, shift: true)]),
  toEnd(CommandGroup.terminal, [KeyChord(LogicalKeyboardKey.end, shift: true)]);

  const AppCommand(this.group, this.usual);

  final CommandGroup group;
  final List<KeyChord> usual;

  bool get runsInTerminal => switch (this) {
    snippets || commandHistory || appearance => false,
    _ => group == CommandGroup.terminal,
  };

  bool get repeats => switch (this) {
    largerText || smallerText || pageUp || pageDown => true,
    _ => false,
  };

  bool get goesToProgramWhenIdle => switch (this) {
    paneLeft || paneRight || paneAbove || paneBelow || pageUp || pageDown || toStart || toEnd => true,
    localTerminal || serialConnection => true,
    _ => false,
  };

  bool get needsDesktopLayout => switch (this) {
    toggleSidebar => true,
    broadcast || saveWorkspace => false,
    _ => group == CommandGroup.split,
  };

  static const digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  Iterable<KeyChord> _presses(KeyChord chord) =>
      this == goToTab ? [for (final digit in digits) chord.withKey(digit)] : [chord];

  KeyChord? accepts(KeyChord chord) => this != goToTab
      ? chord
      : digits.contains(chord.key)
      ? chord.withKey(digits.first)
      : null;

  String labelOf(KeyChord chord) => this == goToTab ? '${chord.label} ... 9' : chord.label;
}

@immutable
class AppShortcuts {
  const AppShortcuts([this._own = const {}]);

  static const termius = AppShortcuts({
    AppCommand.commandPalette: [KeyChord(LogicalKeyboardKey.keyK, ctrl: true)],
    AppCommand.switchTab: [KeyChord(LogicalKeyboardKey.keyJ, ctrl: true)],
    AppCommand.newConnection: [KeyChord(LogicalKeyboardKey.keyT, ctrl: true)],
    AppCommand.localTerminal: [KeyChord(LogicalKeyboardKey.keyL, ctrl: true)],
    AppCommand.serialConnection: [KeyChord.ctrlAlt(LogicalKeyboardKey.keyS)],
    AppCommand.saveWorkspace: [KeyChord(LogicalKeyboardKey.keyS, ctrl: true)],
    AppCommand.broadcast: [KeyChord.ctrlAlt(LogicalKeyboardKey.keyB)],
    AppCommand.snippets: [KeyChord(LogicalKeyboardKey.period, ctrl: true)],
  });

  static final none = AppShortcuts({for (final command in AppCommand.values) command: const []});

  final Map<AppCommand, List<KeyChord>> _own;

  static bool _uses(AppCommand command, List<KeyChord> chords, KeyChord press) =>
      chords.any((chord) => command._presses(chord).contains(press));

  List<KeyChord> of(AppCommand command) =>
      _own[command] ??
      [
        for (final chord in command.usual)
          if (!command._presses(chord).any((press) => _own.entries.any((e) => _uses(e.key, e.value, press)))) chord,
      ];

  bool isUsual(AppCommand command) => listEquals(of(command), command.usual);

  Set<AppCommand> othersUsing(List<KeyChord> chords, {required AppCommand besides}) => {
    for (final command in AppCommand.values)
      if (command != besides && _clash(command, of(command), besides, chords)) command,
  };

  static bool _clash(AppCommand a, List<KeyChord> ofA, AppCommand b, List<KeyChord> ofB) =>
      ofB.any((chord) => b._presses(chord).any((press) => _uses(a, ofA, press)));

  AppShortcuts change(AppCommand command, List<KeyChord> chords) => AppShortcuts({
    for (final MapEntry(key: other, value: own) in _own.entries)
      if (other != command)
        other: [
          for (final chord in own)
            if (!_clash(other, [chord], command, chords)) chord,
        ],
    if (!listEquals(chords, command.usual)) command: chords,
  });

  AppCommand? commandFor(KeyEvent event) {
    final press = KeyChord.pressed(event);
    if (press == null) return null;
    return AppCommand.values.where((command) => _uses(command, of(command), press)).firstOrNull;
  }

  Map<String, Object?> toJson() => {
    for (final command in AppCommand.values)
      if (_own[command] case final chords?) command.name: [for (final chord in chords) chord.toJson()],
  };

  static AppShortcuts fromJson(Object? json) => AppShortcuts({
    if (json is Map<String, dynamic>)
      for (final command in AppCommand.values)
        if (json[command.name] case final List<dynamic> chords)
          command: [for (final chord in chords) ?KeyChord.fromJson(chord)],
  });

  @override
  bool operator ==(Object other) =>
      other is AppShortcuts &&
      other._own.length == _own.length &&
      _own.entries.every((e) => listEquals(other._own[e.key], e.value));

  @override
  int get hashCode => Object.hashAllUnordered(_own.keys);
}
