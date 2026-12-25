import 'package:xterm/xterm.dart';

import '../terminal/terminal_text.dart';
import 'autocomplete.dart';

class CommandRecorder {
  CommandRecorder(this._terminal, this._onCommand, {bool Function()? fullScreen})
    : _fullScreen = fullScreen ?? (() => _terminal.isUsingAltBuffer);

  final Terminal _terminal;
  final void Function(String command) _onCommand;
  final bool Function() _fullScreen;

  static const maxLength = 1000;
  static const _editorPrompts = {':', '/', '?'};

  final _line = LineTracker();
  CellAnchor? _start;
  String _prompt = '';

  var _behind = false;
  _Entered? _waiting;
  static const _echoTime = Duration(seconds: 3);

  void typed(String data, {required bool atPasswordPrompt}) {
    final enter = data.indexOf(RegExp('[\r\n]'));
    if (enter < 0) return _type(data);
    if (enter > 0) _type(data.substring(0, enter));
    if (!atPasswordPrompt) _entered();
    _forget();
    final rest = data.substring(enter + 1);
    if (rest.trim().isEmpty) return;
    _behind = true;
    _line.feed(rest.split(RegExp('[\r\n]')).last);
  }

  void _type(String data) {
    if (data.contains('\x03') || data.contains('\x04')) return _forget();
    if (_start == null && !_behind && !_fullScreen()) {
      final buffer = _terminal.buffer;
      final start = buffer.createAnchor(buffer.cursorX.clamp(0, buffer.viewWidth - 1), buffer.absoluteCursorY);
      _start = start;
      _prompt = _before(start);
    }
    _line.feed(data);
  }

  void skipLine() {
    _forget();
    _behind = true;
  }

  void reset() {
    _forget();
    _waiting?.start.dispose();
    _waiting = null;
  }

  void _forget() {
    _line.reset();
    if (_waiting?.start != _start) _start?.dispose();
    _start = null;
    _behind = false;
  }

  void _entered() {
    final start = _start;
    final typed = _line.line?.trim();
    if (start == null || _fullScreen() || _editorPrompts.contains(_prompt) || typed == '') return;
    _waiting?.start.dispose();
    _waiting = null;
    final shown = _textFrom(start);
    if (typed != null && _shows(shown, typed)) return _onCommandFound(typed);
    final recalled = _before(start) == _prompt ? shown : null;
    _waiting = (start: start, prompt: _prompt, typed: typed, shown: recalled, since: Stopwatch()..start());
  }

  void written() {
    final entered = _waiting;
    if (entered == null) return;
    final shown = _fullScreen() ? null : _textFrom(entered.start);
    final typed = entered.typed;
    final echoed = typed != null && (_shows(shown, typed) || _isOnScreen(entered.prompt, typed));
    final promptIsThere = shown != null && _before(entered.start) == entered.prompt;
    if (typed != null && !echoed && entered.since.elapsed < _echoTime) return;
    _waiting = null;
    entered.start.dispose();
    if (echoed) return _onCommandFound(typed);
    if (typed != null) return;
    final command = !promptIsThere || shown.isEmpty ? entered.shown : shown;
    if (command != null) _onCommandFound(command);
  }

  static bool _shows(String? shown, String typed) => shown != null && shown.startsWith(typed);

  bool _isOnScreen(String prompt, String typed) {
    if (prompt.isEmpty || _fullScreen()) return false;
    final buffer = _terminal.buffer;
    for (var row = buffer.absoluteCursorY; row >= buffer.scrollBack; row--) {
      final text = LogicalLine.at(_terminal, row).text;
      if (text.startsWith(prompt) && _shows(text.substring(prompt.length).trimLeft(), typed)) return true;
    }
    return false;
  }

  void _onCommandFound(String command) {
    final text = command.trim();
    if (text.isNotEmpty && text.length <= maxLength) _onCommand(text);
  }

  String _before(CellAnchor start) =>
      start.attached ? _terminal.buffer.lines[start.y].getText(0, start.x).trimRight() : '';

  String? _textFrom(CellAnchor start) {
    if (!start.attached) return null;
    final lines = _terminal.buffer.lines;
    final first = start.y;
    final wraps = lines[first].isWrapped;
    if (!wraps && lines[first].getText(0, start.x).trim().isEmpty) return null;
    final text = StringBuffer(lines[first].getText(start.x));
    for (var i = first + 1; i < lines.length && lines[i].isWrapped; i++) {
      text.write(lines[i].getText());
    }
    return '$text'.replaceFirst(RegExp(r'\s{8,}\S.*$'), '').trim();
  }
}

typedef _Entered = ({CellAnchor start, String prompt, String? typed, String? shown, Stopwatch since});
