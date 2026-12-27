import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../ssh/local_files.dart';
import '../theme.dart';

final canDropFiles = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

Future<PickedFile> droppedFile(String path) async {
  final file = File(path);
  final size = await FileSystemEntity.isFile(path) ? await file.length() : 0;
  return PickedFile(path.split(RegExp(r'[\\/]')).last, size, file.openRead);
}

class FileDrop extends StatefulWidget {
  const FileDrop({super.key, required this.label, required this.onDropped, required this.child});

  final String label;
  final ValueChanged<List<String>>? onDropped;
  final Widget child;

  @override
  State<FileDrop> createState() => _FileDropState();
}

class _FileDropState extends State<FileDrop> {
  var _over = false;

  @override
  Widget build(BuildContext context) {
    if (!canDropFiles) return widget.child;
    final c = context.colors;
    return DropTarget(
      enable: widget.onDropped != null && Visibility.of(context) && (ModalRoute.of(context)?.isCurrent ?? true),
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (detail) {
        setState(() => _over = false);
        widget.onDropped?.call([for (final file in detail.files) file.path]);
      },
      child: Stack(
        children: [
          Positioned.fill(child: widget.child),
          if (_over)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Color.alphaBlend(c.brand.withValues(alpha: 0.18), c.page.withValues(alpha: 0.7)),
                  child: Center(
                    child: Text(
                      widget.label,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: c.brand, fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
