import 'dart:convert';
import 'dart:typed_data';

import 'byte_reader.dart';
import 'snappy.dart';

String utf16Text(Uint8List bytes, Endian endian) {
  final data = ByteData.sublistView(bytes);
  return String.fromCharCodes([for (var i = 0; i + 1 < bytes.length; i += 2) data.getUint16(i, endian)]);
}

Object? readIdbValue(Uint8List bytes) {
  final wrapper = bytes.length > 2 && bytes[0] == 0xff && bytes[1] == 0x11 ? bytes[2] : null;
  if (wrapper == null) return _Clone(ByteReader(bytes)).read();
  if (wrapper != _snappy) throw const FormatException('the value is in a file of its own');
  return _Clone(ByteReader(unSnappy(Uint8List.sublistView(bytes, 3)))).read();
}

const _snappy = 2;
const _versionTag = 0xff, _trailerTag = 0xfe, _trailerLength = 12;

class _Clone {
  _Clone(this._input);

  final ByteReader _input;
  final _objects = <Object?>[];

  Object? read() {
    while (_input.next == _versionTag) {
      _input
        ..byte()
        ..varint();
      if (_input.next == _trailerTag) _input.take(1 + _trailerLength);
    }
    return _value();
  }

  T _known<T extends Object>(T object) {
    _objects.add(object);
    return object;
  }

  void _skipPadding() {
    while (_input.next == 0) {
      _input.byte();
    }
  }

  Object? _value() {
    _skipPadding();
    final tag = String.fromCharCode(_input.byte());
    switch (tag) {
      case '_' || '-' || '0':
        return null;
      case 'T':
        return true;
      case 'F':
        return false;
      case 'I':
        final zigzag = _input.varint();
        return (zigzag >>> 1) ^ -(zigzag & 1);
      case 'U':
        return _input.varint();
      case 'N':
        return _input.littleEndianDouble();
      case 'D':
        return _known(_input.littleEndianDouble());
      case '"':
        return latin1.decode(_text());
      case 'S':
        return utf8.decode(_text());
      case 'c':
        return utf16Text(_text(), Endian.little);
      case 'o':
        final object = _known(<String, Object?>{});
        _properties(object, end: '{');
        return object;
      case 'A':
        final length = _input.varint();
        final list = _known(<Object?>[]);
        for (var i = 0; i < length; i++) {
          list.add(_value());
        }
        _properties({}, end: r'$');
        _input.varint();
        return list;
      case 'a':
        _input.varint();
        final sparse = _known(<String, Object?>{});
        _properties(sparse, end: '@');
        _input.varint();
        return sparse;
      case '^':
        final id = _input.varint();
        if (id >= _objects.length) throw const FormatException('a reference to nothing');
        return _objects[id];
      default:
        throw FormatException('unknown kind of value $tag');
    }
  }

  Uint8List _text() => _input.take(_input.varint());

  void _properties(Map<String, Object?> into, {required String end}) {
    while (true) {
      _skipPadding();
      if (_input.next == end.codeUnitAt(0)) {
        _input
          ..byte()
          ..varint();
        return;
      }
      into['${_value()}'] = _value();
    }
  }
}
