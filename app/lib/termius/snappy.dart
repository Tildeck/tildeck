import 'dart:typed_data';

import 'byte_reader.dart';

const _mostFromOneByte = 64;

Uint8List unSnappy(Uint8List packed) {
  final input = ByteReader(packed);
  final announced = input.varint();
  if (announced < 0 || announced > packed.length * _mostFromOneByte) {
    throw const FormatException('more Snappy data announced than can follow');
  }
  final output = Uint8List(announced);
  var length = 0;
  void requireRoom(int count) {
    if (length + count > output.length) throw const FormatException('more Snappy data than announced');
  }

  while (!input.isAtEnd) {
    final tag = input.byte();
    if (tag & 3 == 0) {
      final short = tag >> 2;
      final count = 1 + (short < 60 ? short : input.littleEndian(short - 59));
      requireRoom(count);
      output.setAll(length, input.take(count));
      length += count;
      continue;
    }
    final (count, distance) = switch (tag & 3) {
      1 => (4 + ((tag >> 2) & 7), ((tag >> 5) << 8) | input.byte()),
      2 => (1 + (tag >> 2), input.littleEndian(2)),
      _ => (1 + (tag >> 2), input.littleEndian(4)),
    };
    if (distance == 0 || distance > length) throw const FormatException('a Snappy copy from before the start');
    requireRoom(count);
    for (var i = 0; i < count; i++, length++) {
      output[length] = output[length - distance];
    }
  }
  if (length != output.length) throw const FormatException('less Snappy data than announced');
  return output;
}
