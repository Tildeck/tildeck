import 'package:xterm/xterm.dart';

import '../terminal/terminal_text.dart';
import 'autocomplete.dart';
import 'password_prompt.dart';

final _enhancedKey = RegExp(r'\x1b\[(\d{1,5})(?:;(\d+)(?::\d)?)?u');

String withUsualKeys(String input) => input.replaceAllMapped(_enhancedKey, (key) {
  const numpadEnter = 57414, noModifier = '1', ctrl = '5';
  return switch ((int.parse(key[1]!), key[2] ?? noModifier)) {
    (numpadEnter, noModifier) => '\r',
    (final letter && >= 97 && <= 122, ctrl) => String.fromCharCode(letter & 0x1f),
    _ => key[0]!,
  };
});

class CommandLine {
  CommandLine(this.terminal, this.typed, {bool Function()? fullScreen})
    : _fullScreen = fullScreen ?? (() => terminal.isUsingAltBuffer);

  final Terminal terminal;
  final LineTracker typed;
  final bool Function() _fullScreen;
  String? _prompt;
  bool _typedInFullScreen = false;

  void feed(String input) {
    _forgetFullScreenTyping();
    _typedInFullScreen = _fullScreen();
    if (typed.line == '') _prompt = _aroundCursor()?.before;
    typed.feed(input);
  }

  void reset() {
    typed.reset();
    _prompt = null;
    _typedInFullScreen = false;
  }

  String? get text {
    if (_fullScreen()) return null;
    _forgetFullScreenTyping();
    return typed.line ?? _onScreen()?.text;
  }

  bool get echoes {
    final text = typed.line, prompt = _prompt;
    final shown = _aroundCursor()?.before;
    if (text == null || shown == null) return text == null;
    if (shown.endsWith(text)) return true;
    if (prompt == null || !shown.startsWith(prompt) || shown.length == prompt.length) return false;
    final echo = shown.substring(prompt.length);
    return text.startsWith(echo) || echo.startsWith(text);
  }

  bool get isEchoed {
    final text = typed.line;
    if (text == null) return _onScreen() != null;
    return _aroundCursor()?.before.endsWith(text) ?? false;
  }

  bool get isAtPrompt {
    final prompt = _prompt?.trimRight() ?? '';
    final line = _aroundCursor();
    final shown = line?.before.trimRight() ?? '';
    if (line == null || prompt.isEmpty || shown.isEmpty || _fullScreen()) return false;
    if (_beforeRightPrompt(line.after).isNotEmpty) return false;
    return shown == prompt || (!shown.startsWith(prompt) && _looksLike(prompt, shown));
  }

  static const _sameStart = 3;

  static bool _looksLike(String prompt, String shown) =>
      prompt.length >= _sameStart &&
      shown.startsWith(prompt.substring(0, _sameStart)) &&
      shown[shown.length - 1] == prompt[prompt.length - 1];

  static String _beforeRightPrompt(String after) => after.split('  ').first.trimRight();

  bool get cursorAtEnd => _aroundCursor()?.after.trim().isEmpty ?? false;

  bool get atShellPrompt => _atPromptThat(isShellPrompt);

  bool get atUnixShellPrompt => _atPromptThat((line) => isShellPrompt(line) && endsLikeUnixShell(line));

  bool _atPromptThat(bool Function(String line) matches) {
    if (_fullScreen()) return false;
    _forgetFullScreenTyping();
    return typed.line == '' && matches(_aroundCursor()?.before ?? '');
  }

  bool get typesAtShellPrompt => isShellPrompt(_prompt ?? '');

  bool get awaitsPassword => _awaitsAnswerTo(isPasswordPrompt);

  bool get awaitsUsername => _awaitsAnswerTo(isLoginPrompt);

  bool _awaitsAnswerTo(bool Function(String line) prompt) {
    final line = _aroundCursor();
    if (line == null || line.after.trim().isNotEmpty || !prompt(line.before)) return false;
    _forgetFullScreenTyping();
    final text = typed.line;
    return text != null && (text.isEmpty || !line.before.trimRight().endsWith(text.trimRight()));
  }

  bool get asksYesOrNo {
    if (_fullScreen()) return false;
    final line = _aroundCursor();
    if (line == null || line.after.trim().isNotEmpty || !isYesNoQuestion(line.before)) return false;
    final text = typed.line?.trimRight() ?? '';
    return text.isEmpty || !line.before.trimRight().endsWith(text);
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
    if (!_typedInFullScreen || _fullScreen()) return;
    _typedInFullScreen = false;
    if (_onScreen() == null) typed.reset();
  }

  ({String text, bool cursorAtEnd})? _onScreen() {
    final prompt = _prompt;
    final line = _aroundCursor();
    if (prompt == null || prompt.trim().isEmpty || line == null || !line.before.startsWith(prompt)) return null;
    final before = line.before.substring(prompt.length);
    final after = _beforeRightPrompt(line.after);
    return (text: before + after, cursorAtEnd: after.isEmpty);
  }

  ({String before, String after})? _aroundCursor() {
    final buffer = terminal.buffer;
    final cursor = CellOffset(buffer.cursorX, buffer.absoluteCursorY);
    return cursor.y < buffer.lines.length ? LogicalLine.at(terminal, cursor.y).splitAt(cursor) : null;
  }
}
