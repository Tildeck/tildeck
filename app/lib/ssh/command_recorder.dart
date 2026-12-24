import 'package:xterm/xterm.dart';

import 'autocomplete.dart';

/// Finds the commands a user runs, from what is typed and what the screen
/// then shows. Only text the server echoed after a prompt counts, so a
/// password is never one.
class CommandRecorder {
  CommandRecorder(this._terminal, this._onCommand);

  final Terminal _terminal;
  final void Function(String command) _onCommand;

  static const maxLength = 1000;

  final _line = LineTracker();
  CellAnchor? _start;

  /// The rest of a paste with several lines: the screen has not caught up.
  var _behind = false;
  _Entered? _waiting;
  static const _echoTime = Duration(seconds: 3);

  /// Takes what the user typed, before it is sent.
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
    if (!_behind && !_terminal.isUsingAltBuffer) {
      final buffer = _terminal.buffer;
      _start ??= buffer.createAnchor(buffer.cursorX.clamp(0, buffer.viewWidth - 1), buffer.absoluteCursorY);
    }
    _line.feed(data);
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
    if (start == null || _terminal.isUsingAltBuffer || typed == '') return;
    _waiting?.start.dispose();
    _waiting = null;
    final shown = _textFrom(start);
    if (typed != null && _shows(shown, typed)) return _onCommandFound(typed);
    _waiting = (start: start, typed: typed, shown: shown, since: Stopwatch()..start());
  }

  /// To call after output reached the screen: the line that was entered is
  /// complete by then.
  void written() {
    final entered = _waiting;
    if (entered == null) return;
    final shown = _terminal.isUsingAltBuffer ? null : _textFrom(entered.start);
    final typed = entered.typed;
    final echoed = typed != null && _shows(shown, typed);
    if (typed != null && !echoed && entered.since.elapsed < _echoTime) return;
    _waiting = null;
    entered.start.dispose();
    if (echoed) return _onCommandFound(typed);
    if (typed != null) return;
    final command = shown == null || shown.isEmpty ? entered.shown : shown;
    if (command != null) _onCommandFound(command);
  }

  static bool _shows(String? shown, String typed) => shown != null && shown.startsWith(typed);

  void _onCommandFound(String command) {
    final text = command.trim();
    if (text.isNotEmpty && text.length <= maxLength) _onCommand(text);
  }

  /// The line on screen from [start] to its end, over the rows it wraps on;
  /// null when no prompt stands before it.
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
    // A prompt's right-hand part stands at the far end of the row.
    return '$text'.replaceFirst(RegExp(r'\s{8,}\S.*$'), '').trim();
  }
}

typedef _Entered = ({CellAnchor start, String? typed, String? shown, Stopwatch since});
