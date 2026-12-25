import 'package:flutter/material.dart';

import '../theme.dart';

class Arrival extends StatefulWidget {
  const Arrival({super.key, required this.of, required this.child});

  final Object? of;
  final Widget child;

  @override
  State<Arrival> createState() => _ArrivalState();
}

class _ArrivalState extends State<Arrival> with SingleTickerProviderStateMixin {
  late final _shown = AnimationController(vsync: this, value: 1);

  @override
  void didUpdateWidget(Arrival old) {
    super.didUpdateWidget(old);
    final duration = context.shape.arrival;
    if (widget.of == old.of || widget.of == null || duration == Duration.zero) return;
    _shown
      ..duration = duration
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _shown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _shown, child: widget.child);
}
