import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';

import 'terminal_text.dart';

class TerminalSearch extends ChangeNotifier {
  TerminalSearch(this.terminal, this.controller);

  static const maxHits = 500;

  final Terminal terminal;
  final TerminalController controller;

  TerminalTheme? _theme;
  String _query = '';
  List<CellSpan> _hits = const [];
  int _current = -1;
  CellAnchor? _currentAnchor;
  final _marks = <TerminalHighlight>[];
  Timer? _timer;
  var _lastScan = Duration.zero;
  bool _following = false;

  int get count => _hits.length;

  int get position => _current + 1;
  bool get isEmpty => _query.isEmpty;
  CellSpan? get current => _current < 0 ? null : _hits[_current];

  void find(String query, TerminalTheme theme) {
    _theme = theme;
    _query = query;
    if (!_following) {
      _following = true;
      terminal.addListener(_outputArrived);
    }
    _scan();
    _choose(_hits.length - 1);
  }

  void step(int by) {
    if (_hits.isNotEmpty) _choose((_current + by) % _hits.length);
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    if (_following) terminal.removeListener(_outputArrived);
    _following = false;
    _query = '';
    _hits = const [];
    _choose(-1);
  }

  static const _shortestPause = Duration(milliseconds: 200);

  void _outputArrived() {
    if (_query.isEmpty) return;
    final pause = _lastScan * 5;
    _timer ??= Timer(pause < _shortestPause ? _shortestPause : pause, () {
      _timer = null;
      final anchor = _currentAnchor;
      final place = anchor != null && anchor.attached ? anchor.offset : null;
      _scan();
      final kept = place == null ? -1 : _hits.indexWhere((hit) => hit.begin == place);
      _choose(kept >= 0 ? kept : _hits.length - 1);
    });
  }

  void _scan() {
    final time = Stopwatch()..start();
    final needle = _query.toLowerCase();
    final found = <CellSpan>[];
    if (needle.isNotEmpty) {
      var row = terminal.buffer.lines.length - 1;
      while (row >= 0 && found.length < maxHits) {
        final line = LogicalLine.at(terminal, row);
        row = line.firstRow - 1;
        final text = line.text.toLowerCase();
        if (text.length != line.text.length) continue;
        final inLine = <CellSpan>[];
        for (var at = text.indexOf(needle); at >= 0; at = text.indexOf(needle, at + needle.length)) {
          inLine.add(line.span(at, at + needle.length));
        }
        found.addAll(inLine.reversed.take(maxHits - found.length));
      }
    }
    _hits = found.reversed.toList();
    _lastScan = time.elapsed;
  }

  void _choose(int index) {
    _current = index;
    _currentAnchor?.dispose();
    _currentAnchor = index < 0 ? null : terminal.buffer.createAnchorFromOffset(_hits[index].begin);
    for (final mark in _marks) {
      mark.dispose();
    }
    _marks.clear();
    final theme = _theme;
    if (theme != null) {
      for (final (i, hit) in _hits.indexed) {
        _marks.add(
          controller.highlight(
            p1: terminal.buffer.createAnchorFromOffset(hit.begin),
            p2: terminal.buffer.createAnchorFromOffset(hit.end),
            color: (i == index ? theme.searchHitBackgroundCurrent : theme.searchHitBackground).withValues(alpha: 0.45),
          ),
        );
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
