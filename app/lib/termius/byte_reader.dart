import 'dart:typed_data';

class ByteReader {
  ByteReader(this.bytes, [this.position = 0]);

  final Uint8List bytes;
  int position;

  bool get isAtEnd => position >= bytes.length;

  int? get next => isAtEnd ? null : bytes[position];

  int byte() => take(1).single;

  Uint8List take(int count) {
    final start = position, end = start + count;
    if (start < 0 || count < 0 || end > bytes.length) throw const FormatException('the data ends early');
    position = end;
    return Uint8List.sublistView(bytes, start, end);
  }

  int varint() {
    var value = 0;
    for (var shift = 0; shift < 64; shift += 7) {
      final part = byte();
      value |= (part & 0x7f) << shift;
      if (part < 0x80) return value;
    }
    throw const FormatException('the number is too long');
  }

  int littleEndian(int count) {
    var value = 0;
    for (final (i, part) in take(count).indexed) {
      value |= part << (8 * i);
    }
    return value;
  }

  double littleEndianDouble() => ByteData.sublistView(take(8)).getFloat64(0, Endian.little);
}
