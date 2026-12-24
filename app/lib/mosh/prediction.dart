import 'package:xterm/xterm.dart';

class _Guess {
  _Guess(this.row, this.column, this.char, {required this.stateNum, required this.at, required this.epoch});
  final int row;
  final int column;
  final int char;

  final int stateNum;
  final int at;
  final int epoch;
}

class TypingPredictor {
  TypingPredictor(this.terminal);

  final Terminal terminal;

  final _guesses = <_Guess>[];
  int _epoch = 1;
  int _confirmedEpoch = 0;

  int? _waitFor;

  int _start = 0;
  bool _slow = false;
  bool _verySlow = false;

  bool drawn = false;

  void typed(String text, {required int stateNum, required double? rtt, required int now}) {
    _measure(rtt, now);
    for (final char in text.runes) {
      if (_waitFor != null) {
        _waitFor = stateNum;
        continue;
      }
      final buffer = terminal.buffer;
      final last = _guesses.lastOrNull;
      final row = last?.row ?? buffer.cursorY;
      final column = last == null ? buffer.cursorX : (last.char == _blank ? last.column : last.column + 1);
      if (last == null) _start = column;
      if (char == 0x7f && column > _start) {
        _guess(row, column - 1, _blank, stateNum, now);
      } else if (_oneCell(char) && column < terminal.viewWidth - 1 && _empty(row, column)) {
        _guess(row, column, char, stateNum, now);
      } else {
        _startOver(stateNum);
      }
    }
  }

  static const _blank = 0;

  void _guess(int row, int column, int char, int stateNum, int now) =>
      _guesses.add(_Guess(row, column, char, stateNum: stateNum, at: now, epoch: _epoch));

  void _startOver(int stateNum) {
    _epoch++;
    _waitFor = stateNum;
  }

  void answered(int? echoAck, {required double? rtt, required int now}) {
    _measure(rtt, now);
    if (echoAck == null) return;
    while (_guesses.isNotEmpty && _guesses.first.stateNum <= echoAck) {
      final guess = _guesses.removeAt(0);
      if (_guesses.any((g) => g.row == guess.row && g.column == guess.column)) continue;
      final shown = _content(guess.row, guess.column);
      if (shown == guess.char || (_isBlank(shown) && _isBlank(guess.char))) {
        if (!_isBlank(guess.char) && guess.epoch > _confirmedEpoch) _confirmedEpoch = guess.epoch;
      } else {
        final newest = _guesses.lastOrNull?.stateNum ?? echoAck;
        _guesses.clear();
        _startOver(newest);
      }
    }
    if (_waitFor case final wait? when wait <= echoAck) _waitFor = null;
  }

  void forget(int stateNum) {
    _guesses.clear();
    _startOver(stateNum);
  }

  void draw() {
    drawn = false;
    if (!_slow) return;
    final style = CursorStyle();
    if (_verySlow) style.setUnderline();
    for (final guess in _guesses) {
      if (guess.epoch > _confirmedEpoch || guess.row >= terminal.viewHeight || guess.column >= terminal.viewWidth) {
        break;
      }
      final blank = guess.char == _blank;
      _line(guess.row).setCell(guess.column, guess.char, blank ? 0 : 1, blank ? CursorStyle.empty : style);
      terminal.setCursor(blank ? guess.column : guess.column + 1, guess.row);
      drawn = true;
    }
  }

  void _measure(double? rtt, int now) {
    final waiting = _guesses.isEmpty ? 0 : now - _guesses.first.at;
    _slow = waiting > 250 || (rtt ?? 0) > (_slow ? 20 : 30);
    _verySlow = waiting > 250 || (rtt ?? 0) > (_verySlow ? 50 : 80);
  }

  BufferLine _line(int row) => terminal.buffer.lines[terminal.buffer.scrollBack + row];

  int _content(int row, int column) =>
      row < terminal.viewHeight && column < terminal.viewWidth ? _line(row).getCodePoint(column) : _blank;

  bool _empty(int row, int column) =>
      _isBlank(_content(row, column)) || _guesses.any((g) => g.row == row && g.column == column);

  static bool _isBlank(int char) => char == _blank || char == 0x20;

  static bool _oneCell(int char) =>
      (char >= 0x20 && char < 0x7f) ||
      (char >= 0xa1 && char < 0x300) ||
      (char >= 0x370 && char < 0x483) ||
      (char >= 0x5d0 && char < 0x5eb);
}
