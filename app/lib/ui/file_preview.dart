import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../files/entry.dart';
import '../files/image_header.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'file_texts.dart';

Future<void> showImagePreview(
  BuildContext context, {
  required RemoteEntry entry,
  required Uint8List bytes,
  required VoidCallback onDownload,
}) {
  final page = _ImagePreview(entry: entry, bytes: bytes, onDownload: onDownload);
  if (!isDesktopLayout(context)) {
    return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog(insetPadding: const EdgeInsets.all(40), clipBehavior: Clip.antiAlias, child: page),
  );
}

Future<ImageProvider?> _smallEnough(Uint8List file) async {
  const longestSide = 2048;
  final buffer = await ui.ImmutableBuffer.fromUint8List(file);
  try {
    final header = await ui.ImageDescriptor.encoded(buffer);
    final width = header.width, height = header.height, pixels = width * height;
    final isTooLarge = pixels > mostPixelsToDecode(file) || pixels > mostPixelsOfAnimation && await _isAnimated(header);
    header.dispose();
    if (isTooLarge) return null;
    final scale = min(1.0, longestSide / max(width, height));
    int scaled(int side) => max(1, (side * scale).round());
    return ResizeImage(MemoryImage(file), width: scaled(width), height: scaled(height));
  } finally {
    buffer.dispose();
  }
}

Future<bool> _isAnimated(ui.ImageDescriptor header) async {
  final codec = await header.instantiateCodec();
  final frames = codec.frameCount;
  codec.dispose();
  return frames > 1;
}

class _ImagePreview extends StatefulWidget {
  const _ImagePreview({required this.entry, required this.bytes, required this.onDownload});

  final RemoteEntry entry;
  final Uint8List bytes;
  final VoidCallback onDownload;

  @override
  State<_ImagePreview> createState() => _ImagePreviewState();
}

class _ImagePreviewState extends State<_ImagePreview> {
  late final _image = _smallEnough(widget.bytes);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    Widget message(String text) => Center(
      child: Text(text, style: TextStyle(color: c.muted)),
    );
    return Scaffold(
      key: const ValueKey('imagePreview'),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.entry.name, textDirection: TextDirection.ltr, overflow: TextOverflow.ellipsis),
            Text(
              formatSize(widget.bytes.length, localeOf(context)),
              textDirection: TextDirection.ltr,
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const ValueKey('previewDownload'),
            tooltip: t.download,
            icon: const Icon(Icons.download_rounded),
            onPressed: () {
              Navigator.pop(context);
              widget.onDownload();
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: SizedBox.expand(
          child: FutureBuilder(
            future: _image,
            builder: (_, header) => switch (header) {
              AsyncSnapshot(hasError: true) => message(t.imageUnreadable),
              AsyncSnapshot(data: final image?) => InteractiveViewer(
                maxScale: 12,
                child: Image(
                  image: image,
                  fit: BoxFit.scaleDown,
                  errorBuilder: (_, _, _) => message(t.imageUnreadable),
                ),
              ),
              AsyncSnapshot(connectionState: ConnectionState.done) => message(t.fileErrorTooLarge),
              _ => const SizedBox(),
            },
          ),
        ),
      ),
    );
  }
}
