import 'package:xterm/xterm.dart';

class LogicalLine {
  static const _maxRows = 100;

  LogicalLine._(this.firstRow, this.lastRow, this.text, this._cells, this._end);

  factory LogicalLine.at(Terminal terminal, int row) {
    final lines = terminal.buffer.lines;
    var first = row;
    while (first > 0 && row - first < _maxRows && lines[first].isWrapped) {
      first--;
    }
    var last = row;
    while (last + 1 < lines.length && last - row < _maxRows && lines[last + 1].isWrapped) {
      last++;
    }
    final text = StringBuffer();
    final cells = <CellOffset>[];
    var end = 0;
    for (var y = first; y <= last; y++) {
      final line = lines[y];
      final width = line.getTrimmedLength(line.length).clamp(0, line.length);
      if (width > 0) end = width;
      for (var x = 0; x < width; x++) {
        final code = line.getCodePoint(x);
        final character = code == 0 ? ' ' : CellClusters.textOf(code);
        text.write(character);
        for (var i = 0; i < character.length; i++) {
          cells.add(CellOffset(x, y));
        }
        if (line.getWidth(x) == 2) x++;
      }
    }
    return LogicalLine._(first, last, text.toString(), cells, end);
  }

  final int firstRow;
  final int lastRow;
  final String text;
  final List<CellOffset> _cells;
  final int _end;

  ({String before, String after}) splitAt(CellOffset cell) {
    final at = _cells.indexWhere((c) => !c.isBefore(cell));
    if (at >= 0) return (before: text.substring(0, at), after: text.substring(at));
    final written = _cells.isEmpty || _cells.last.y != cell.y ? 0 : _end;
    return (before: '$text${' ' * (cell.x - written).clamp(0, cell.x)}', after: '');
  }

  CellSpan span(int start, int end) {
    final last = _cells[end - 1];
    return CellSpan(_cells[start], CellOffset(last.x + 1, last.y));
  }
}

class CellSpan {
  const CellSpan(this.begin, this.end);

  final CellOffset begin;
  final CellOffset end;

  bool contains(CellOffset cell) => begin.isBeforeOrSame(cell) && cell.isBefore(end);

  @override
  bool operator ==(Object other) => other is CellSpan && other.begin == begin && other.end == end;

  @override
  int get hashCode => Object.hash(begin, end);
}

class TerminalLink {
  const TerminalLink({required this.address, required this.text, required this.span});

  final String address;
  final String text;
  final CellSpan span;

  bool get hidesAddress {
    String plain(String s) => s.trim().replaceFirst(RegExp(r'/$'), '');
    return plain(text) != plain(address);
  }
}

final _address = RegExp(
  '(?:https?://|mailto:)[^\\s<>"\'`{}|\\\\^\\u2500-\\u257f\\u200e\\u200f\\u202a-\\u202e\\u2066-\\u2069]+',
  caseSensitive: false,
);

String _withoutTail(String match) {
  var end = match.length;
  while (end > 0) {
    final last = match[end - 1];
    if ('.,;:!?'.contains(last)) {
      end--;
      continue;
    }
    final open = switch (last) {
      ')' => '(',
      ']' => '[',
      _ => null,
    };
    if (open == null) break;
    final body = match.substring(0, end);
    if (open.allMatches(body).length >= last.allMatches(body).length) break;
    end--;
  }
  return match.substring(0, end);
}

TerminalLink? linkAt(Terminal terminal, CellOffset cell) {
  if (cell.y < 0 || cell.y >= terminal.buffer.lines.length) return null;
  final line = LogicalLine.at(terminal, cell.y);
  final linked = terminal.linkAt(cell);
  if (linked != null) {
    var start = -1, end = -1;
    for (var i = 0; i < line._cells.length; i++) {
      if (terminal.linkAt(line._cells[i]) != linked) {
        if (end >= 0 && line._cells[end].isAfterOrSame(cell)) break;
        start = -1;
        continue;
      }
      if (start < 0) start = i;
      end = i;
    }
    if (start < 0) return null;
    return TerminalLink(address: linked, text: line.text.substring(start, end + 1), span: line.span(start, end + 1));
  }
  for (final match in _address.allMatches(line.text)) {
    final address = _withoutTail(match[0]!);
    if (address.isEmpty) continue;
    final span = line.span(match.start, match.start + address.length);
    if (span.contains(cell)) return TerminalLink(address: address, text: address, span: span);
  }
  return null;
}
