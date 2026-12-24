import 'package:xterm/xterm.dart';

import '../terminal/terminal_text.dart';
import 'autocomplete.dart';
import 'password_prompt.dart';

class CommandLine {
  CommandLine(this.terminal, this.typed);

  final Terminal terminal;
  final LineTracker typed;
  String? _prompt;
  bool _typedInFullScreen = false;

  void feed(String input) {
    _forgetFullScreenTyping();
    _typedInFullScreen = terminal.isUsingAltBuffer;
    if (typed.line == '') _prompt = _aroundCursor()?.before;
    typed.feed(input);
  }

  void reset() {
    typed.reset();
    _prompt = null;
    _typedInFullScreen = false;
  }

  String? get text {
    if (terminal.isUsingAltBuffer) return null;
    _forgetFullScreenTyping();
    return typed.line ?? _onScreen()?.text;
  }

  bool get cursorAtEnd => _aroundCursor()?.after.trim().isEmpty ?? false;

  bool get awaitsPassword {
    final line = _aroundCursor();
    if (line == null || line.after.trim().isNotEmpty || !isPasswordPrompt(line.before)) return false;
    _forgetFullScreenTyping();
    final text = typed.line;
    return text != null && (text.isEmpty || !line.before.trimRight().endsWith(text.trimRight()));
  }

  String? inputFor(String command) {
    final known = typed.line;
    if (known != null) return completionInput(known, command);
    final shown = _onScreen();
    if (shown == null) return null;
    final input = completionInput(shown.text, command);
    return shown.cursorAtEnd ? input : '\x05$input';
  }

  void _forgetFullScreenTyping() {
    if (!_typedInFullScreen || terminal.isUsingAltBuffer) return;
    _typedInFullScreen = false;
    typed.reset();
  }

  ({String text, bool cursorAtEnd})? _onScreen() {
    final prompt = _prompt;
    final line = _aroundCursor();
    if (prompt == null || prompt.trim().isEmpty || line == null || !line.before.startsWith(prompt)) return null;
    final before = line.before.substring(prompt.length);
    final after = line.after.split('  ').first.trimRight();
    return (text: before + after, cursorAtEnd: after.isEmpty);
  }

  ({String before, String after})? _aroundCursor() {
    final buffer = terminal.buffer;
    final cursor = CellOffset(buffer.cursorX, buffer.absoluteCursorY);
    return cursor.y < buffer.lines.length ? LogicalLine.at(terminal, cursor.y).splitAt(cursor) : null;
  }
}
