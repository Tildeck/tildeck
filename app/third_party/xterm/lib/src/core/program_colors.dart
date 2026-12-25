/// The colours a program changed: 0 to 255 in the palette, and those of the
/// text, the background, and the cursor.
typedef ProgramColors = Map<int, int>;

const programForeground = 256;
const programBackground = 257;
const programCursor = 258;

/// Reads `rgb:RR/GG/BB`, with one to four digits each, and `#RRGGBB`, also
/// shorter or longer, as X11 does. Null when it is something else.
int? parseProgramColor(String spec) {
  final channels = switch (spec) {
    _ when spec.startsWith('rgb:') => spec.substring(4).split('/'),
    _ when spec.startsWith('#') && spec.length % 3 == 1 => _threeParts(spec.substring(1)),
    _ => const <String>[],
  };
  if (channels.length != 3) return null;
  var color = 0;
  for (final channel in channels) {
    if (!_hexDigits.hasMatch(channel)) return null;
    final value = int.parse(channel, radix: 16);
    final highest = (1 << (channel.length * 4)) - 1;
    color = color << 8 | (value * 255 / highest).round();
  }
  return color;
}

List<String> _threeParts(String digits) {
  final length = digits.length ~/ 3;
  return [for (var i = 0; i < 3; i++) digits.substring(i * length, (i + 1) * length)];
}

final _hexDigits = RegExp(r'^[0-9a-fA-F]{1,4}$');

String programColorSpec(int color) => 'rgb:${[
      for (final shift in [16, 8, 0]) ((color >> shift & 0xff) * 0x101).toRadixString(16).padLeft(4, '0'),
    ].join('/')}';
