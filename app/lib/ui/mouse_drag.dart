import 'dart:async';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'item_selection.dart' show draggingWithMouse;

class DragScroll {
  final listKey = GlobalKey();
  final controller = ScrollController();
  Timer? _timer;
  double _step = 0;

  void follow(Offset position) {
    final box = listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    const edge = 48.0;
    final y = box.globalToLocal(position).dy;
    _step = y < edge
        ? -12
        : y > box.size.height - edge
        ? 12
        : 0;
    _timer ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (_step == 0 || !controller.hasClients) return;
      controller.jumpTo((controller.offset + _step).clamp(0, controller.position.maxScrollExtent));
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    stop();
    controller.dispose();
  }
}

class MouseDrag<T extends Object> extends StatelessWidget {
  const MouseDrag({
    super.key,
    required this.data,
    required this.icon,
    required this.label,
    required this.onMove,
    required this.onEnd,
    required this.child,
  });

  final T data;
  final IconData icon;
  final String label;
  final ValueChanged<Offset> onMove;
  final VoidCallback onEnd;
  final Widget child;

  @override
  Widget build(BuildContext context) => draggingWithMouse
      ? Draggable<T>(
          data: data,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          onDragUpdate: (drag) => onMove(drag.globalPosition),
          onDragEnd: (_) => onEnd(),
          feedback: _DragChip(icon: icon, label: label),
          child: child,
        )
      : child;
}

class _DragChip extends StatelessWidget {
  const _DragChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: Colors.transparent,
      child: Container(
        margin: const EdgeInsets.only(left: 12, top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: c.brand,
          borderRadius: BorderRadius.circular(10),
          boxShadow: [BoxShadow(color: c.shadow, blurRadius: 14, offset: const Offset(0, 4))],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: c.brandContrast),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(color: c.brandContrast, fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
