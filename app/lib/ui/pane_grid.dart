import 'dart:math' show max;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../terminal/pane_tree.dart';
import '../theme.dart';

class PaneTreeView<T extends Object> extends StatefulWidget {
  const PaneTreeView({super.key, required this.root, required this.paneBuilder, required this.onResized});

  final PaneNode<T> root;
  final Widget Function(T pane) paneBuilder;
  final VoidCallback onResized;

  static const minWidth = 240.0;
  static const minHeight = 140.0;
  static const divider = 6.0;

  @override
  State<PaneTreeView<T>> createState() => _PaneTreeViewState<T>();
}

class _PaneTreeViewState<T extends Object> extends State<PaneTreeView<T>> {
  void _move(PaneSplit<T> split, int index, double delta, double room) {
    if (room <= 0) return;
    final shares = split.shares;
    final pair = shares[index] + shares[index + 1];
    var min = (split.axis == Axis.horizontal ? PaneTreeView.minWidth : PaneTreeView.minHeight) / room;
    if (2 * min > pair) min = pair / 6;
    final first = (shares[index] + delta / room).clamp(min, pair - min);
    setState(() {
      shares[index] = first;
      shares[index + 1] = pair - first;
    });
  }

  void _even(PaneSplit<T> split) {
    setState(() => split.shares.fillRange(0, split.shares.length, 1 / split.shares.length));
    widget.onResized();
  }

  Widget _node(PaneNode<T> node, String path) => switch (node) {
    PaneLeaf(:final pane) => ClipRect(child: widget.paneBuilder(pane)),
    PaneSplit() => _split(node, path),
  };

  Widget _split(PaneSplit<T> split, String path) => LayoutBuilder(
    builder: (context, box) {
      final across = split.axis == Axis.horizontal;
      final dividers = PaneTreeView.divider * (split.children.length - 1);
      final room = max(0.0, (across ? box.maxWidth : box.maxHeight) - dividers);
      return Flex(
        direction: split.axis,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, child) in split.children.indexed) ...[
            if (i > 0)
              _Divider(
                key: ValueKey('divider-$path${i - 1}'),
                vertical: across,
                onDrag: (delta) => _move(split, i - 1, delta, room),
                onDropped: widget.onResized,
                onReset: () => _even(split),
              ),
            SizedBox(
              width: across ? room * split.shares[i] : null,
              height: across ? null : room * split.shares[i],
              child: _node(child, '$path$i.'),
            ),
          ],
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => _node(widget.root, '');
}

class _Divider extends StatelessWidget {
  const _Divider({
    super.key,
    required this.vertical,
    required this.onDrag,
    required this.onDropped,
    required this.onReset,
  });

  final bool vertical;
  final ValueChanged<double> onDrag;
  final VoidCallback onDropped;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return MouseRegion(
      cursor: vertical ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragUpdate: vertical ? (d) => onDrag(rtl ? -d.delta.dx : d.delta.dx) : null,
        onHorizontalDragEnd: vertical ? (_) => onDropped() : null,
        onVerticalDragUpdate: vertical ? null : (d) => onDrag(d.delta.dy),
        onVerticalDragEnd: vertical ? null : (_) => onDropped(),
        onDoubleTap: onReset,
        child: SizedBox(
          width: vertical ? PaneTreeView.divider : double.infinity,
          height: vertical ? double.infinity : PaneTreeView.divider,
          child: Center(
            child: Container(
              width: vertical ? 1 : double.infinity,
              height: vertical ? double.infinity : 1,
              color: c.line,
            ),
          ),
        ),
      ),
    );
  }
}
