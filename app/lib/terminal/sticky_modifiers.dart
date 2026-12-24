import 'package:flutter/foundation.dart';

enum Latch { off, once, locked }

const _firstHebrewLetter = 0x05d0;
const _latinKeysOfHebrewLetters = 'tcdsvuzjyhlfkonibxg;p.mera,';

String latinKeyOf(String character) {
  final letter = character.codeUnitAt(0) - _firstHebrewLetter;
  return letter >= 0 && letter < _latinKeysOfHebrewLetters.length ? _latinKeysOfHebrewLetters[letter] : character;
}

String? controlCharacter(String character) {
  if (character.length != 1) return null;
  if (character == '?') return '\x7f';
  final code = switch (character) {
    ' ' => 0x40,
    '/' => 0x5f,
    _ => character.toUpperCase().codeUnitAt(0),
  };
  return code >= 0x40 && code <= 0x5f ? String.fromCharCode(code & 0x1f) : null;
}

class StickyModifiers extends ChangeNotifier {
  StickyModifiers({this.now = DateTime.now});

  static const doubleTap = Duration(milliseconds: 400);

  final DateTime Function() now;
  Latch _ctrl = Latch.off;
  Latch _alt = Latch.off;
  DateTime? _tappedAt;

  Latch get ctrl => _ctrl;
  Latch get alt => _alt;

  void tapCtrl() {
    _ctrl = _tapped(_ctrl);
    notifyListeners();
  }

  void tapAlt() {
    _alt = _tapped(_alt);
    notifyListeners();
  }

  Latch _tapped(Latch latch) {
    final last = _tappedAt;
    final at = _tappedAt = now();
    return switch (latch) {
      Latch.off => Latch.once,
      Latch.once when last != null && at.difference(last) <= doubleTap => Latch.locked,
      Latch.once || Latch.locked => Latch.off,
    };
  }

  ({bool ctrl, bool alt}) take() {
    final held = (ctrl: _ctrl != Latch.off, alt: _alt != Latch.off);
    if (_ctrl == Latch.once || _alt == Latch.once) {
      if (_ctrl == Latch.once) _ctrl = Latch.off;
      if (_alt == Latch.once) _alt = Latch.off;
      notifyListeners();
    }
    return held;
  }

  void release() {
    if (_ctrl == Latch.off && _alt == Latch.off) return;
    _ctrl = _alt = Latch.off;
    notifyListeners();
  }

  String applyTo(String text) {
    if (text.runes.length != 1 || (_ctrl == Latch.off && _alt == Latch.off)) return text;
    final held = take();
    final key = latinKeyOf(text);
    final typed = held.ctrl ? controlCharacter(key) ?? key : key;
    return held.alt ? '\x1b$typed' : typed;
  }
}
