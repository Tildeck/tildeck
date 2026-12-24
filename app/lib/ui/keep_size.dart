import 'package:flutter/widgets.dart';

class KeepSize extends StatefulWidget {
  const KeepSize({super.key, required this.shown, required this.child});

  final bool shown;
  final Widget child;

  @override
  State<KeepSize> createState() => _KeepSizeState();
}

class _KeepSizeState extends State<KeepSize> {
  Size? _lastShown;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (widget.shown) _lastShown = box.biggest;
      final size = _lastShown ?? box.biggest;
      return OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: size.width,
        maxWidth: size.width,
        minHeight: size.height,
        maxHeight: size.height,
        child: widget.child,
      );
    },
  );
}
