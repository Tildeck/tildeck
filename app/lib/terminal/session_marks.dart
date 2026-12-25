import 'package:flutter/widgets.dart' show TextDirection;

enum SessionMark { dropped, reconnected }

const terminalModesReset =
    '\x1b\\\x1b]8;;\x1b\\\x1b[?1049l\x1b[r\x1b[0m\x1b(B\x0f\x1b[4l'
    '\x1b[?1;5;6;9;1000;1002;1003;1004;1005;1006;1015;2004;2026l\x1b[?7;25h\x1b[?12l\x1b[ q\x1b>'
    '\x1b[<99u\x1b[>4m\x1b]104\x1b\\\x1b]110\x1b\\\x1b]111\x1b\\\x1b]112\x1b\\';

String timedMark(String time, String text, TextDirection direction) => switch (direction) {
  TextDirection.ltr => '[$time] $text',
  TextDirection.rtl => '${String.fromCharCodes(text.runes.toList().reversed)} [$time]',
};

String markLine(SessionMark mark, String text, {required bool atLineStart}) {
  final color = switch (mark) {
    SessionMark.dropped => 33,
    SessionMark.reconnected => 32,
  };
  return '${atLineStart ? '' : '\r\n'}\x1b[${color}m$text\x1b[0m\r\n';
}
