import 'package:xterm/src/core/program_colors.dart';

class EscapeEmitter {
  const EscapeEmitter();

  String primaryDeviceAttributes() {
    return '\x1b[?1;2c';
  }

  String secondaryDeviceAttributes() {
    const model = 0;
    const version = 0;
    return '\x1b[>$model;$version;0c';
  }

  String tertiaryDeviceAttributes() {
    return '\x1bP!|00000000\x1b\\';
  }

  String operatingStatus() {
    return '\x1b[0n';
  }

  String cursorPosition(int x, int y) {
    return '\x1b[$y;${x}R';
  }

  String pasted(String text) {
    var result = text.replaceAll('\r\n', '\r').replaceAll('\n', '\r');
    while (result.contains(_pasteEnd)) {
      result = result.replaceAll(_pasteEnd, '');
    }
    return result;
  }

  static final _pasteEnd = RegExp('(?:\x1b\\[|\x9b)201~');

  String bracketedPaste(String text) {
    return '\x1b[200~$text\x1b[201~';
  }

  String focus(bool focused) {
    return focused ? '\x1b[I' : '\x1b[O';
  }

  String keyboardFlags(int flags) {
    return '\x1b[?${flags}u';
  }

  String modifyOtherKeys(int level) {
    return '\x1b[>4;${level}m';
  }

  String modeState(int mode, bool? enabled, {required bool isDec}) {
    final state = switch (enabled) { true => 1, false => 2, null => 0 };
    return '\x1b[${isDec ? '?' : ''}$mode;$state\$y';
  }

  String color(String code, int color) {
    return '\x1b]$code;${programColorSpec(color)}\x1b\\';
  }

  String size(int rows, int cols) {
    return '\x1b[8;$rows;${cols}t';
  }
}
