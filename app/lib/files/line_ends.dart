class LineEnds {
  LineEnds._(this._lines, this._ends, this.usual, this.mixed);

  factory LineEnds.of(String text) {
    final lines = <String>[];
    final ends = <String>[];
    var start = 0;
    for (final end in _any.allMatches(text)) {
      lines.add(text.substring(start, end.start));
      ends.add(end[0]!);
      start = end.end;
    }
    lines.add(text.substring(start));
    var usual = '\n';
    int count(String end) => ends.where((e) => e == end).length;
    for (final other in const ['\r\n', '\r']) {
      if (count(other) > count(usual)) usual = other;
    }
    final mixed = ends.any((end) => end != usual);
    return LineEnds._(mixed ? lines : const [], mixed ? ends : const [], usual, mixed);
  }

  static final _any = RegExp(r'\r\n|\n|\r');

  static String plain(String text) => text.contains('\r') ? text.replaceAll(_any, '\n') : text;

  final List<String> _lines;
  final List<String> _ends;
  final String usual;
  final bool mixed;

  String restore(String text) {
    if (!mixed) return usual == '\n' ? text : text.replaceAll('\n', usual);
    final now = text.split('\n');
    final lastNow = now.length - 1, lastBefore = _lines.length - 1;
    final shorter = lastNow < lastBefore ? lastNow : lastBefore;
    var above = 0;
    while (above < shorter && now[above] == _lines[above]) {
      above++;
    }
    var below = 0;
    while (below < shorter - above && now[lastNow - 1 - below] == _lines[lastBefore - 1 - below]) {
      below++;
    }
    final endOf = <String, String>{};
    for (var i = above; i < lastBefore - below; i++) {
      endOf[_lines[i]] = endOf.containsKey(_lines[i]) && endOf[_lines[i]] != _ends[i] ? usual : _ends[i];
    }
    final out = StringBuffer();
    for (var i = 0; i < lastNow; i++) {
      out
        ..write(now[i])
        ..write(
          i < above
              ? _ends[i]
              : i >= lastNow - below
              ? _ends[lastBefore - lastNow + i]
              : endOf[now[i]] ?? usual,
        );
    }
    out.write(now[lastNow]);
    return out.toString();
  }
}
