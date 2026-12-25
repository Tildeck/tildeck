import 'dart:math';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';
import '../ssh/autocomplete.dart';
import '../theme.dart';
import 'terminal_suggestions.dart';

class SuggestionPopup extends StatelessWidget {
  const SuggestionPopup({
    super.key,
    required this.view,
    required this.terminal,
    required this.scroll,
    required this.padding,
    required this.suggestions,
    required this.marked,
    required this.onSuggestion,
    this.inCorner = false,
  });

  final GlobalKey<TerminalViewState> view;
  final Terminal terminal;
  final ScrollController scroll;
  final double padding;
  final List<Suggestion> suggestions;
  final int marked;
  final ValueChanged<Suggestion> onSuggestion;
  final bool inCorner;

  static const rowHeight = 30.0;
  static const _width = 420.0;
  static const _describedWidth = 620.0;
  static const _hintHeight = 26.0;
  static const _characterWidth = 7.9;
  static const _widestName = 220.0;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final names = suggestions.where((s) => s.description != null).map((s) => s.label.length);
    final width = names.isEmpty ? _width : _describedWidth;
    return CustomSingleChildLayout(
      delegate: inCorner ? _InCorner(width) : _AtCursor(view, terminal, scroll, padding, width),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          boxShadow: [BoxShadow(color: c.shadow, blurRadius: 18, offset: const Offset(0, 6))],
        ),
        child: Material(
          key: const ValueKey('suggestionPopup'),
          color: c.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: c.line),
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              final showsHint = box.maxHeight >= rowHeight * 2 + _hintHeight;
              final fits = max(1, (box.maxHeight - (showsHint ? _hintHeight : 0)) ~/ rowHeight);
              final first = marked < fits ? 0 : marked - fits + 1;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, suggestion) in suggestions.indexed.skip(first).take(fits))
                    _Row(
                      key: ValueKey('suggestion-$i'),
                      suggestion: suggestion,
                      nameWidth: names.isEmpty ? 0 : min(_widestName, _characterWidth * names.reduce(max)),
                      marked: i == marked,
                      onTap: () => onSuggestion(suggestion),
                    ),
                  if (showsHint)
                    Container(
                      height: _hintHeight,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      alignment: AlignmentDirectional.centerStart,
                      color: c.raised,
                      child: Text(
                        marked < 0 ? t.suggestionKeys : t.suggestionKeysMarked,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.muted),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.suggestion, required this.nameWidth, required this.marked, required this.onTap});

  final Suggestion suggestion;
  final double nameWidth;
  final bool marked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final name = Text(
      firstLineOf(suggestion.label),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: c.ink),
    );
    return Semantics(
      button: true,
      selected: marked,
      child: InkWell(
        canRequestFocus: false,
        onTap: onTap,
        child: Container(
          height: SuggestionPopup.rowHeight,
          color: marked ? c.brand.withValues(alpha: 0.18) : null,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: [
                Icon(suggestionIcon(suggestion.kind), size: 16, color: marked ? c.brand : c.muted),
                const SizedBox(width: 10),
                if (suggestion.description case final description?) ...[
                  ConstrainedBox(
                    constraints: BoxConstraints(minWidth: nameWidth, maxWidth: SuggestionPopup._widestName),
                    child: name,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: c.muted),
                    ),
                  ),
                ] else
                  Expanded(child: name),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CursorMoves implements Listenable {
  _CursorMoves(this.terminal, this.scroll);

  final Terminal terminal;
  final ScrollController scroll;

  @override
  void addListener(VoidCallback listener) {
    terminal.addListener(listener);
    scroll.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    terminal.removeListener(listener);
    scroll.removeListener(listener);
  }
}

class _InCorner extends SingleChildLayoutDelegate {
  const _InCorner(this.width);

  final double width;

  static const _edge = 6.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints(
    maxWidth: min(width, max(0, constraints.maxWidth - 2 * _edge)),
    maxHeight: max(SuggestionPopup.rowHeight, constraints.maxHeight - 2 * _edge),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(_edge, size.height - childSize.height - _edge);

  @override
  bool shouldRelayout(_InCorner old) => old.width != width;
}

class _AtCursor extends SingleChildLayoutDelegate {
  _AtCursor(this.view, this.terminal, this.scroll, this.padding, this.width)
    : super(relayout: _CursorMoves(terminal, scroll));

  final GlobalKey<TerminalViewState> view;
  final Terminal terminal;
  final ScrollController scroll;
  final double padding;
  final double width;

  static const _gap = 4.0;
  static const _edge = 6.0;
  static const _outOfSight = Offset(-10000, -10000);

  Rect? _cursor(Size size) {
    final cell = view.currentState?.renderTerminal.cellSize;
    if (cell == null || !scroll.hasClients || scroll.position.extentAfter >= cell.height) return null;
    final buffer = terminal.buffer;
    final aboveView = max(0, buffer.height * cell.height - (size.height - 2 * padding));
    final at =
        Offset(buffer.cursorX * cell.width + padding, buffer.absoluteCursorY * cell.height + padding - aboveView) &
        cell;
    return at.top < 0 || at.top > size.height ? null : at;
  }

  static ({bool below, double room}) _room(Rect cursor, Size size) {
    final below = size.height - cursor.bottom - _gap - _edge;
    final above = cursor.top - _gap - _edge;
    return below >= above ? (below: true, room: below) : (below: false, room: above);
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final size = constraints.biggest;
    final cursor = _cursor(size);
    final room = cursor == null ? size.height : _room(cursor, size).room;
    return BoxConstraints(
      maxWidth: min(width, max(0, size.width - 2 * _edge)),
      maxHeight: max(SuggestionPopup.rowHeight, room),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final cursor = _cursor(size);
    if (cursor == null) return _outOfSight;
    final left = cursor.left.clamp(_edge, max(_edge, size.width - childSize.width - _edge)).toDouble();
    return Offset(left, _room(cursor, size).below ? cursor.bottom + _gap : cursor.top - _gap - childSize.height);
  }

  @override
  bool shouldRelayout(_AtCursor old) => old.terminal != terminal || old.scroll != scroll || old.width != width;
}
