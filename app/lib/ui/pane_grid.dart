import 'dart:math' show max, min;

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
  double _usualLeast(PaneSplit<T> split) =>
      split.axis == Axis.horizontal ? PaneTreeView.minWidth : PaneTreeView.minHeight;

  void _move(PaneSplit<T> split, int index, double delta, double room) {
    if (room <= 0) return;
    final least = split.leastSizes(room, usual: _usualLeast(split));
    final sizes = split.sizes(room, usual: _usualLeast(split));
    final pair = sizes[index] + sizes[index + 1];
    sizes[index] = max(least[index], min(sizes[index] + delta, pair - least[index + 1]));
    sizes[index + 1] = pair - sizes[index];
    setState(() => split.shares.setAll(0, sizes.map((size) => size / room)));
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
      final sizes = split.sizes(room, usual: _usualLeast(split));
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
              width: across ? sizes[i] : null,
              height: across ? null : sizes[i],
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
