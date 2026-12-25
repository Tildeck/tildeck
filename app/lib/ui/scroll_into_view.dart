import 'package:flutter/material.dart';

class ScrollIntoView extends StatefulWidget {
  const ScrollIntoView({super.key, required this.when, required this.child});

  final bool when;
  final Widget child;

  @override
  State<ScrollIntoView> createState() => _ScrollIntoViewState();
}

class _ScrollIntoViewState extends State<ScrollIntoView> {
  @override
  void didUpdateWidget(ScrollIntoView old) {
    super.didUpdateWidget(old);
    if (widget.when && !old.when) WidgetsBinding.instance.addPostFrameCallback((_) => _show());
  }

  void _show() {
    if (!mounted) return;
    for (final edge in [
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    ]) {
      Scrollable.ensureVisible(context, alignmentPolicy: edge);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
