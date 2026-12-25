import 'package:xterm/xterm.dart';

enum KeyAction { snippets, history, paste, attach, password, appearance, clear }

enum StickyKey { ctrl, alt }

const _named = {
  'esc': (TerminalKey.escape, 'Esc'),
  'tab': (TerminalKey.tab, 'Tab'),
  'enter': (TerminalKey.enter, 'Enter'),
  'backspace': (TerminalKey.backspace, 'Bksp'),
  'insert': (TerminalKey.insert, 'Ins'),
  'delete': (TerminalKey.delete, 'Del'),
  'home': (TerminalKey.home, 'Home'),
  'end': (TerminalKey.end, 'End'),
  'pgup': (TerminalKey.pageUp, 'PgUp'),
  'pgdn': (TerminalKey.pageDown, 'PgDn'),
  'left': (TerminalKey.arrowLeft, '\u2190'),
  'up': (TerminalKey.arrowUp, '\u2191'),
  'down': (TerminalKey.arrowDown, '\u2193'),
  'right': (TerminalKey.arrowRight, '\u2192'),
  'f1': (TerminalKey.f1, 'F1'),
  'f2': (TerminalKey.f2, 'F2'),
  'f3': (TerminalKey.f3, 'F3'),
  'f4': (TerminalKey.f4, 'F4'),
  'f5': (TerminalKey.f5, 'F5'),
  'f6': (TerminalKey.f6, 'F6'),
  'f7': (TerminalKey.f7, 'F7'),
  'f8': (TerminalKey.f8, 'F8'),
  'f9': (TerminalKey.f9, 'F9'),
  'f10': (TerminalKey.f10, 'F10'),
  'f11': (TerminalKey.f11, 'F11'),
  'f12': (TerminalKey.f12, 'F12'),
};

const _arrows = {TerminalKey.arrowLeft, TerminalKey.arrowUp, TerminalKey.arrowDown, TerminalKey.arrowRight};

const _repeating = {'left', 'up', 'down', 'right', 'pgup', 'pgdn', 'backspace', 'delete'};

class BarKey {
  const BarKey._(
    this.id,
    this.label, {
    this.key,
    this.text,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
    this.sticky,
    this.action,
    this.repeats = false,
  });

  final String id;
  final String label;
  final TerminalKey? key;
  final String? text;
  final bool ctrl;
  final bool alt;
  final bool shift;
  final StickyKey? sticky;
  final KeyAction? action;

  final bool repeats;

  bool get isArrow => _arrows.contains(key);

  static BarKey typing(String text) => parse('text:$text')!;

  static BarKey? parse(String id) {
    if (id.startsWith('text:')) {
      final text = id.substring(5);
      return text.isEmpty ? null : BarKey._(id, text, text: text);
    }
    if (id.startsWith('action:')) {
      final action = KeyAction.values.where((a) => a.name == id.substring(7)).firstOrNull;
      return action == null ? null : BarKey._(id, action.name, action: action);
    }
    if (id == 'ctrl') return const BarKey._('ctrl', 'Ctrl', sticky: StickyKey.ctrl);
    if (id == 'alt') return const BarKey._('alt', 'Alt', sticky: StickyKey.alt);
    var rest = id;
    bool modifier(String name) {
      if (!rest.startsWith('$name+') || rest.length <= name.length + 1) return false;
      rest = rest.substring(name.length + 1);
      return true;
    }

    final ctrl = modifier('ctrl');
    final alt = modifier('alt');
    final shift = modifier('shift');
    final prefix = '${ctrl ? '^' : ''}${alt ? 'Alt+' : ''}${shift ? '\u21e7' : ''}';
    if (rest == 'space') return BarKey._(id, '${prefix}Space', text: ' ', ctrl: ctrl, alt: alt);
    final named = _named[rest];
    if (named != null) {
      final (key, label) = named;
      return BarKey._(
        id,
        '$prefix$label',
        key: key,
        ctrl: ctrl,
        alt: alt,
        shift: shift,
        repeats: _repeating.contains(rest),
      );
    }
    if (rest.runes.length != 1 || (!ctrl && !alt)) return null;
    return BarKey._(id, '$prefix${rest.toUpperCase()}', text: rest, ctrl: ctrl, alt: alt);
  }
}

class KeyGroup {
  const KeyGroup({required this.id, required this.keys, this.name, this.shown = true});

  final String id;

  final String? name;
  final List<String> keys;
  final bool shown;

  bool get custom => name != null;

  KeyGroup copyWith({String? name, List<String>? keys, bool? shown}) =>
      KeyGroup(id: id, name: name ?? this.name, keys: keys ?? this.keys, shown: shown ?? this.shown);

  Map<String, Object?> toJson() => {
    'id': id,
    'shown': shown,
    if (custom) ...{'name': name, 'keys': keys},
  };
}

const _symbols = ['|', '/', '-', '~', '_', r'$', '*', '&', ';', '"'];

class KeyBarLayout {
  const KeyBarLayout(this.groups);

  static final standard = KeyBarLayout([
    const KeyGroup(id: 'basic', keys: ['esc', 'tab', 'ctrl', 'alt']),
    const KeyGroup(id: 'arrows', keys: ['up', 'down', 'left', 'right']),
    KeyGroup(id: 'tools', keys: [for (final a in KeyAction.values) 'action:${a.name}']),
    KeyGroup(id: 'symbols', keys: [for (final s in _symbols) 'text:$s']),
    const KeyGroup(id: 'control', keys: ['ctrl+c', 'ctrl+d', 'ctrl+z', 'ctrl+l', 'ctrl+r']),
    const KeyGroup(id: 'navigation', keys: ['home', 'end', 'pgup', 'pgdn']),
    const KeyGroup(id: 'editing', keys: ['shift+tab', 'insert', 'delete'], shown: false),
    KeyGroup(id: 'functions', keys: [for (var i = 1; i <= 12; i++) 'f$i'], shown: false),
  ]);

  factory KeyBarLayout.fromJson(List<Object?>? stored) {
    if (stored == null || stored.isEmpty) return standard;
    final builtIn = {for (final g in standard.groups) g.id: g};
    final groups = <String, KeyGroup>{};
    for (final item in stored) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String) continue;
      final shown = item['shown'] != false;
      final known = builtIn[id];
      final name = item['name'];
      final keys = item['keys'];
      if (known != null) {
        groups[id] = known.copyWith(shown: shown);
      } else if (name is String && keys is List) {
        groups[id] = KeyGroup(
          id: id,
          name: name,
          shown: shown,
          keys: [
            for (final key in keys)
              if (key is String && BarKey.parse(key) != null) key,
          ],
        );
      }
    }
    return KeyBarLayout([
      ...groups.values,
      for (final g in standard.groups)
        if (!groups.containsKey(g.id)) g,
    ]);
  }

  final List<KeyGroup> groups;

  List<Map<String, Object?>> toJson() => [for (final g in groups) g.toJson()];

  List<KeyGroup> get shown => [
    for (final g in groups)
      if (g.shown && g.keys.isNotEmpty) g,
  ];
}

abstract final class Keypad {
  static const keys = [
    ['esc', 'tab', 'shift+tab', 'insert', 'home', 'pgup'],
    ['ctrl', 'alt', 'backspace', 'delete', 'end', 'pgdn'],
    ['left', 'up', 'down', 'right', 'space', 'enter'],
    ['f1', 'f2', 'f3', 'f4', 'f5', 'f6'],
    ['f7', 'f8', 'f9', 'f10', 'f11', 'f12'],
  ];

  static final control = _rows('abcdefghijklmnopqrstuvwxyz[]\\^_'.split(''), 8, (c) => 'ctrl+$c')
    ..last.add('ctrl+space');

  static final symbols = _rows(r'''~`!@#$%^&*()-_=+[]{}\|;:'",.<>/?'''.split(''), 8, (c) => 'text:$c');

  static List<List<String>> _rows(List<String> characters, int columns, String Function(String) id) => [
    for (var i = 0; i < characters.length; i += columns) [for (final c in characters.skip(i).take(columns)) id(c)],
  ];
}
