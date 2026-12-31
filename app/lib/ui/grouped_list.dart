import 'package:flutter/material.dart';

import '../theme.dart';

class GroupedList extends StatelessWidget {
  const GroupedList({super.key, required this.children, this.indent = 60});

  final List<Widget> children;
  final double indent;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (i, child) in children.indexed)
        GroupedRow(first: i == 0, last: i == children.length - 1, indent: indent, child: child),
    ],
  );
}

class GroupedRow extends StatelessWidget {
  const GroupedRow({super.key, required this.first, required this.last, this.indent = 60, required this.child});

  static bool holds(BuildContext context) =>
      context.shape.phone && context.findAncestorWidgetOfExactType<GroupedRow>() != null;

  final bool first;
  final bool last;
  final double indent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final phone = context.shape.phone;
    final round = phone ? Radius.circular(context.shape.cardRadius) : Radius.zero;
    return Material(
      color: phone ? c.raised : Colors.transparent,
      clipBehavior: phone ? Clip.antiAlias : Clip.none,
      borderRadius: BorderRadius.vertical(top: first ? round : Radius.zero, bottom: last ? round : Radius.zero),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          child,
          if (phone && !first)
            PositionedDirectional(
              top: 0,
              start: indent,
              end: 0,
              child: IgnorePointer(
                child: ColoredBox(color: c.line, child: const SizedBox(height: 1)),
              ),
            ),
        ],
      ),
    );
  }
}
