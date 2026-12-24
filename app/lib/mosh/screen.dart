import 'dart:math';
import 'dart:typed_data';

import 'package:xterm/xterm.dart';

class _Screen {
  _Screen.of(Terminal terminal)
    : width = terminal.viewWidth,
      rows = [
        for (var y = 0; y < terminal.viewHeight; y++) _row(terminal, y).data.sublist(0, terminal.viewWidth * _cell),
      ],
      cursorX = terminal.buffer.cursorX,
      cursorY = terminal.buffer.cursorY,
      style = CursorStyle(
        foreground: terminal.cursor.foreground,
        background: terminal.cursor.background,
        attrs: terminal.cursor.attrs,
      ),
      cursorVisible = terminal.cursorVisibleMode,
      reversed = terminal.reverseDisplayMode,
      bracketedPaste = terminal.bracketedPasteMode,
      reportFocus = terminal.reportFocusMode,
      mouse = terminal.mouseMode,
      mouseReport = terminal.mouseReportMode;

  static const _cell = 4;

  final int width;
  final List<Uint32List> rows;
  final int cursorX;
  final int cursorY;
  final CursorStyle style;
  final bool cursorVisible;
  final bool reversed;
  final bool bracketedPaste;
  final bool reportFocus;
  final MouseMode mouse;
  final MouseReportMode mouseReport;

  static BufferLine _row(Terminal terminal, int y) => terminal.buffer.lines[terminal.buffer.scrollBack + y];

  void show(Terminal terminal) {
    for (var y = 0; y < terminal.viewHeight; y++) {
      final line = _row(terminal, y);
      if (y >= rows.length || width < terminal.viewWidth) line.eraseRange(0, terminal.viewWidth, CursorStyle.empty);
      if (y < rows.length) line.data.setRange(0, min(width, terminal.viewWidth) * _cell, rows[y]);
    }
    terminal
      ..setCursor(cursorX, cursorY)
      ..setCursorVisibleMode(cursorVisible)
      ..setReverseDisplayMode(reversed)
      ..setBracketedPasteMode(bracketedPaste)
      ..setReportFocusMode(reportFocus)
      ..setMouseMode(mouse)
      ..setMouseReportMode(mouseReport);
    terminal.cursor
      ..foreground = style.foreground
      ..background = style.background
      ..attrs = style.attrs;
  }
}

class MoshScreens {
  MoshScreens(this.terminal) {
    terminal.write('\x1b[?1049h\x1b[2J\x1b[H\x1b[?1h');
    _kept[0] = _Screen.of(terminal);
  }

  final Terminal terminal;
  final _kept = <int, _Screen>{};
  int _shown = 0;

  void before(int oldNum, {required int oldestNeeded}) {
    if (oldNum != _shown) {
      _kept[oldNum]!.show(terminal);
      _shown = oldNum;
    }
    _kept.removeWhere((state, _) => state < oldestNeeded);
  }

  void after(int newNum) {
    _kept[newNum] = _Screen.of(terminal);
    _shown = newNum;
  }

  void restore() => _kept[_shown]!.show(terminal);
}
