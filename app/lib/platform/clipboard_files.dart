import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../files/document_store.dart';
import '../files/files_platform.dart';
import '../files/memory_store.dart';

typedef ClipboardFiles = ({Chosen files, bool pictures});

bool clipboardFilesSupported = Platform.isWindows || Platform.isAndroid;

const _windows = MethodChannel('tildeck/clipboard');

Future<ClipboardFiles?> clipboardFiles() async {
  if (Platform.isAndroid) return DocumentStore.clipboard();
  return switch (await _windows.invokeMapMethod<String, Object?>('files')) {
    {'paths': final List<Object?> paths} => (files: await localChoice(paths.cast()), pictures: false),
    {'png': final Uint8List png} => _picture(png),
    {'bitmap': final Uint8List bitmap} => _picture(await pngOfBitmap(bitmap)),
    _ => null,
  };
}

ClipboardFiles _picture(Uint8List png) {
  final name = 'picture-${DateFormat('yyyyMMdd-HHmmss', 'en').format(DateTime.now())}.png';
  final store = MemoryStore(name, png);
  return (files: (store: store, entries: [store.entry]), pictures: true);
}

Future<Uint8List> pngOfBitmap(Uint8List bitmap) async {
  const fileHeader = 14, plainHeader = 40, maskedColours = 3, maskedColoursAndAlpha = 6;
  final header = ByteData.sublistView(bitmap);
  final headerSize = header.getUint32(0, Endian.little);
  final bitsPerPixel = header.getUint16(14, Endian.little);
  final masks = headerSize != plainHeader
      ? 0
      : switch (header.getUint32(16, Endian.little)) {
          maskedColours => 3,
          maskedColoursAndAlpha => 4,
          _ => 0,
        };
  final named = header.getUint32(32, Endian.little);
  final palette = named == 0 && bitsPerPixel <= 8 ? 1 << bitsPerPixel : named;
  final start = ByteData(fileHeader)
    ..setUint16(0, 0x424d)
    ..setUint32(2, fileHeader + bitmap.length, Endian.little)
    ..setUint32(10, fileHeader + headerSize + (masks + palette) * 4, Endian.little);
  final file = BytesBuilder(copy: false)
    ..add(start.buffer.asUint8List())
    ..add(bitmap);
  final codec = await ui.instantiateImageCodec(file.takeBytes());
  final image = (await codec.getNextFrame()).image;
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  } finally {
    image.dispose();
    codec.dispose();
  }
}
