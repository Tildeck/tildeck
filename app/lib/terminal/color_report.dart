import 'dart:ui';

String colorReport(int code, Color color) {
  String channel(double value) => (value * 0xffff).round().toRadixString(16).padLeft(4, '0');
  return '\x1b]$code;rgb:${channel(color.r)}/${channel(color.g)}/${channel(color.b)}\x1b\\';
}
