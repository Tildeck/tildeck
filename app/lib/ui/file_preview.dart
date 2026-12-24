import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../files/entry.dart';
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

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.entry, required this.bytes, required this.onDownload});

  final RemoteEntry entry;
  final Uint8List bytes;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Scaffold(
      key: const ValueKey('imagePreview'),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(entry.name, textDirection: TextDirection.ltr, overflow: TextOverflow.ellipsis),
            Text(
              formatSize(bytes.length, localeOf(context)),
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
              onDownload();
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: SizedBox.expand(
          child: InteractiveViewer(
            maxScale: 12,
            child: Image.memory(
              bytes,
              fit: BoxFit.scaleDown,
              errorBuilder: (_, _, _) => Center(
                child: Text(t.imageUnreadable, style: TextStyle(color: c.muted)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
