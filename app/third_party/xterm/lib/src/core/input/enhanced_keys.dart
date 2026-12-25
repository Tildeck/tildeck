import 'package:xterm/src/core/input/handler.dart';
import 'package:xterm/src/core/input/keys.dart';

enum TerminalKeyAction { press, repeat, release }

/// Keys in the form a program asked for, so that it can tell Shift+Enter from
/// Enter: the kitty keyboard protocol (its flags 1 and 2), and xterm's
/// modifyOtherKeys. What keeps its usual form is left to the next handler.
class EnhancedKeysHandler implements TerminalInputHandler {
  const EnhancedKeysHandler();

  static const disambiguates = 1;
  static const reportsEvents = 2;
  static const supportedFlags = disambiguates | reportsEvents;

  static const _usual = CascadeInputHandler([KeytabInputHandler(), CtrlInputHandler(), AltInputHandler()]);

  @override
  String? call(TerminalKeyboardEvent event) =>
      event.state.keyboardFlags == 0 ? _modifiedOtherKey(event) : _kittyKey(event);

  String? _kittyKey(TerminalKeyboardEvent event) {
    final flags = event.state.keyboardFlags;
    final released = event.action == TerminalKeyAction.release;
    if (flags & disambiguates == 0 && !released) return null;

    final key = event.key;
    final modifiers = _modifiersOf(event);
    final eventType = flags & reportsEvents == 0 || event.action == TerminalKeyAction.press
        ? ''
        : ':${event.action.index + 1}';
    final detail = modifiers == 1 && eventType.isEmpty ? '' : ';$modifiers$eventType';

    if (_letterKeys[key] case final letter?) return '\x1b[${detail.isEmpty ? '' : '1$detail'}$letter';
    if (_numberKeys[key] case final number?) return '\x1b[$number$detail~';
    if (key == TerminalKey.escape) return '\x1b[27${detail}u';
    if (key == TerminalKey.numpadEnter) return '\x1b[57414${detail}u';

    final code = _codeOf(key);
    if (code == null) return null;
    final staysUsual = _keepsUsualForm.contains(key) ? released || modifiers == 1 : !released && _types(event);
    return staysUsual ? null : '\x1b[$code${detail}u';
  }

  String? _modifiedOtherKey(TerminalKeyboardEvent event) {
    final modifiers = _modifiersOf(event);
    if (event.state.modifyOtherKeys == 0 || modifiers == 1) return null;
    final key = event.key;
    final code = key == TerminalKey.escape ? 27 : _codeOf(key);
    if (code == null) return null;
    final looksLikeAnother = switch (key) {
      TerminalKey.enter || TerminalKey.escape => true,
      TerminalKey.tab => event.ctrl,
      _ => event.ctrl && _usual(event) == null,
    };
    if (!looksLikeAnother) return null;
    final isLetter = code >= 97 && code <= 122;
    return '\x1b[27;$modifiers;${isLetter && event.shift ? code - 32 : code}~';
  }

  static int _modifiersOf(TerminalKeyboardEvent event) =>
      1 + (event.shift ? 1 : 0) + (event.alt ? 2 : 0) + (event.ctrl ? 4 : 0);

  static bool _types(TerminalKeyboardEvent event) => !event.ctrl && !event.alt;

  static int? _codeOf(TerminalKey key) {
    if (key.index >= TerminalKey.keyA.index && key.index <= TerminalKey.keyZ.index) {
      return 97 + key.index - TerminalKey.keyA.index;
    }
    if (key == TerminalKey.digit0) return 48;
    if (key.index >= TerminalKey.digit1.index && key.index <= TerminalKey.digit9.index) {
      return 49 + key.index - TerminalKey.digit1.index;
    }
    return _codes[key];
  }
}

const _keepsUsualForm = {TerminalKey.enter, TerminalKey.tab, TerminalKey.backspace};

const _letterKeys = {
  TerminalKey.arrowUp: 'A',
  TerminalKey.arrowDown: 'B',
  TerminalKey.arrowRight: 'C',
  TerminalKey.arrowLeft: 'D',
  TerminalKey.home: 'H',
  TerminalKey.end: 'F',
  TerminalKey.f1: 'P',
  TerminalKey.f2: 'Q',
  TerminalKey.f4: 'S',
};

const _numberKeys = {
  TerminalKey.insert: 2,
  TerminalKey.delete: 3,
  TerminalKey.pageUp: 5,
  TerminalKey.pageDown: 6,
  TerminalKey.f3: 13,
  TerminalKey.f5: 15,
  TerminalKey.f6: 17,
  TerminalKey.f7: 18,
  TerminalKey.f8: 19,
  TerminalKey.f9: 20,
  TerminalKey.f10: 21,
  TerminalKey.f11: 23,
  TerminalKey.f12: 24,
};

const _codes = {
  TerminalKey.enter: 13,
  TerminalKey.tab: 9,
  TerminalKey.backspace: 127,
  TerminalKey.space: 32,
  TerminalKey.minus: 45,
  TerminalKey.equal: 61,
  TerminalKey.bracketLeft: 91,
  TerminalKey.bracketRight: 93,
  TerminalKey.backslash: 92,
  TerminalKey.semicolon: 59,
  TerminalKey.quote: 39,
  TerminalKey.backquote: 96,
  TerminalKey.comma: 44,
  TerminalKey.period: 46,
  TerminalKey.slash: 47,
};
