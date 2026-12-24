import 'dart:math';
import 'dart:typed_data';

import 'package:xterm/xterm.dart';

import 'wire.dart';

class _Screen {
  _Screen.of(Terminal terminal)
    : width = terminal.viewWidth,
      rows = [
        for (var y = 0; y < terminal.viewHeight; y++)
          (cells: _row(terminal, y).data.sublist(0, terminal.viewWidth * _cell), wrapped: _row(terminal, y).isWrapped),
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
      scrollKeys = terminal.altBufferMouseScrollMode,
      mouse = terminal.mouseMode,
      mouseReport = terminal.mouseReportMode;

  static const _cell = 4;

  final int width;
  final List<({Uint32List cells, bool wrapped})> rows;
  final int cursorX;
  final int cursorY;
  final CursorStyle style;
  final bool cursorVisible;
  final bool reversed;
  final bool bracketedPaste;
  final bool reportFocus;
  final bool scrollKeys;
  final MouseMode mouse;
  final MouseReportMode mouseReport;

  static BufferLine _row(Terminal terminal, int y) => terminal.buffer.lines[terminal.buffer.scrollBack + y];

  void show(Terminal terminal) {
    final hidden = max(0, cursorY - terminal.viewHeight + 1);
    for (var y = 0; y < terminal.viewHeight; y++) {
      final line = _row(terminal, y);
      final row = rows.elementAtOrNull(hidden + y);
      if (row == null || width < terminal.viewWidth) line.eraseRange(0, terminal.viewWidth, CursorStyle.empty);
      if (row != null) line.data.setRange(0, min(width, terminal.viewWidth) * _cell, row.cells);
      line.isWrapped = row?.wrapped ?? false;
    }
    terminal
      ..setCursor(cursorX, cursorY - hidden)
      ..setCursorVisibleMode(cursorVisible)
      ..setReverseDisplayMode(reversed)
      ..setBracketedPasteMode(bracketedPaste)
      ..setReportFocusMode(reportFocus)
      ..setAltBufferMouseScrollMode(scrollKeys)
      ..setMouseMode(mouse)
      ..setMouseReportMode(mouseReport);
    terminal.cursor
      ..foreground = style.foreground
      ..background = style.background
      ..attrs = style.attrs;
  }
}

void keepScreenInScrollback(Terminal terminal) {
  final rows = _Screen.of(terminal).rows;
  terminal.write('\x1b[?1049l');
  if (terminal.buffer.cursorX > 0) terminal.write('\r\n');
  final last = rows.lastIndexWhere((row) => row.cells.any((value) => value != 0));
  for (var y = 0; y <= last; y++) {
    terminal.buffer.currentLine
      ..data.setAll(0, rows[y].cells)
      ..isWrapped = y > 0 && rows[y].wrapped;
    terminal.write('\r\n');
  }
}

class ServerScreen {
  ServerScreen(Terminal window)
    : terminal = Terminal(
        onBell: () => window.onBell?.call(),
        onTitleChange: (title) => window.onTitleChange?.call(title),
        onPrivateOSC: (code, arguments) => window.onPrivateOSC?.call(code, arguments),
        linksOf: window,
      ) {
    terminal.write('\x1b[?1049h\x1b[2J\x1b[H');
    _kept[0] = _Screen.of(terminal);
  }

  final Terminal terminal;
  final _kept = <int, _Screen>{};
  int _current = 0;

  void apply(HostChange change, {required int from, required int to, required Iterable<int> keep}) {
    if (from != _current) {
      final base = _kept[from]!;
      terminal.resize(base.width, base.rows.length);
      base.show(terminal);
    }
    if (change.size case (final width, final height)?) terminal.resize(width, height);
    terminal.write(change.text);
    _kept[to] = _Screen.of(terminal);
    _current = to;
    _kept.removeWhere((state, _) => !keep.contains(state));
  }

  bool get hasTextBelowCursor {
    final lines = terminal.buffer.lines;
    var row = terminal.buffer.absoluteCursorY + 1;
    while (row < lines.length && lines[row].isWrapped) {
      row++;
    }
    for (; row < lines.length; row++) {
      if (lines[row].getText(0, terminal.viewWidth).trim().isNotEmpty) return true;
    }
    return false;
  }

  void showOn(Terminal window) => _kept[_current]!.show(window);
}
