import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'ocb.dart';

const shutdownState = -1;

const _protocolVersion = 2;

class _Writer {
  final _out = BytesBuilder(copy: false);

  void number(int field, int value) {
    _varint(field << 3);
    _varint(value);
  }

  void bytes(int field, List<int> value) {
    _varint(field << 3 | 2);
    _varint(value.length);
    _out.add(value);
  }

  Uint8List take() => _out.takeBytes();

  void _varint(int value) {
    while (value & ~0x7f != 0) {
      _out.addByte(value & 0x7f | 0x80);
      value >>>= 7;
    }
    _out.addByte(value);
  }
}

Iterable<({int field, int number, Uint8List bytes})> _fields(Uint8List data) sync* {
  final none = Uint8List(0);
  var at = 0;
  int varint() {
    var value = 0;
    for (var shift = 0; shift < 70; shift += 7) {
      if (at >= data.length) break;
      final byte = data[at++];
      if (shift < 64) value |= (byte & 0x7f) << shift;
      if (byte < 0x80) return value;
    }
    throw const FormatException('a number is cut short');
  }

  while (at < data.length) {
    final tag = varint();
    final field = tag >>> 3;
    switch (tag & 7) {
      case 0:
        yield (field: field, number: varint(), bytes: none);
      case 2:
        final length = varint();
        if (length < 0 || length > data.length - at) throw const FormatException('a field is cut short');
        yield (field: field, number: 0, bytes: Uint8List.sublistView(data, at, at + length));
        at += length;
      case final kind:
        final skip = switch (kind) {
          1 => 8,
          5 => 4,
          _ => throw const FormatException('an unknown field kind'),
        };
        at += skip;
    }
  }
}

class _LimitedMessage implements Sink<List<int>> {
  static const _maxLength = 4 * 1024 * 1024;

  final _out = BytesBuilder(copy: false);

  @override
  void add(List<int> part) {
    if (_out.length + part.length > _maxLength) throw const FormatException('a message is too large');
    _out.add(part);
  }

  @override
  void close() {}

  Uint8List take() => _out.takeBytes();
}

class Instruction {
  const Instruction({
    required this.oldNum,
    required this.newNum,
    required this.ackNum,
    required this.throwawayNum,
    required this.diff,
    this.version = _protocolVersion,
  });

  final int oldNum;
  final int newNum;
  final int ackNum;
  final int throwawayNum;
  final Uint8List diff;
  final int version;

  bool get understood => version == _protocolVersion;

  static final _random = Random.secure();

  static Uint8List _unpack(Uint8List compressed) {
    final message = _LimitedMessage();
    zlib.decoder.startChunkedConversion(message)
      ..add(compressed)
      ..close();
    return message.take();
  }

  Uint8List encode() {
    final message = _Writer()
      ..number(1, version)
      ..number(2, oldNum)
      ..number(3, newNum)
      ..number(4, ackNum)
      ..number(5, throwawayNum)
      ..bytes(6, diff)
      ..bytes(7, [for (var i = _random.nextInt(17); i > 0; i--) _random.nextInt(256)]);
    return Uint8List.fromList(zlib.encode(message.take()));
  }

  static Instruction decode(Uint8List compressed) {
    final numbers = List.filled(6, 0);
    var diff = Uint8List(0);
    for (final f in _fields(_unpack(compressed))) {
      if (f.field > 0 && f.field < 6) numbers[f.field] = f.number;
      if (f.field == 6) diff = f.bytes;
    }
    return Instruction(
      version: numbers[1],
      oldNum: numbers[2],
      newNum: numbers[3],
      ackNum: numbers[4],
      throwawayNum: numbers[5],
      diff: diff,
    );
  }
}

sealed class UserEvent {
  const UserEvent();
}

class KeysEvent extends UserEvent {
  const KeysEvent(this.keys);
  final Uint8List keys;
}

class ResizeEvent extends UserEvent {
  const ResizeEvent(this.width, this.height);
  final int width;
  final int height;
}

Uint8List encodeUserEvents(Iterable<UserEvent> events) {
  final message = _Writer();
  void instruction(int field, _Writer content) => message.bytes(1, (_Writer()..bytes(field, content.take())).take());

  final keys = BytesBuilder(copy: false);
  void flush() {
    if (keys.isNotEmpty) instruction(2, _Writer()..bytes(4, keys.takeBytes()));
  }

  for (final event in events) {
    switch (event) {
      case KeysEvent():
        keys.add(event.keys);
      case ResizeEvent(:final width, :final height):
        flush();
        instruction(
          3,
          _Writer()
            ..number(5, width)
            ..number(6, height),
        );
    }
  }
  flush();
  return message.take();
}

class HostChange {
  const HostChange({required this.text, this.size, this.echoAck});

  final String text;
  final (int, int)? size;
  final int? echoAck;

  static HostChange decode(Uint8List diff) {
    final output = BytesBuilder(copy: false);
    (int, int)? size;
    int? echoAck;
    for (final instruction in _fields(diff)) {
      if (instruction.field != 1) continue;
      for (final part in _fields(instruction.bytes)) {
        var width = 0;
        var height = 0;
        for (final value in _fields(part.bytes)) {
          if (part.field == 2 && value.field == 4) output.add(value.bytes);
          if (part.field == 3 && value.field == 5) width = value.number;
          if (part.field == 3 && value.field == 6) height = value.number;
          if (part.field == 7 && value.field == 8) echoAck = value.number;
        }
        if (_fits(width) && _fits(height)) size = (width, height);
      }
    }
    return HostChange(text: utf8.decode(output.takeBytes(), allowMalformed: true), size: size, echoAck: echoAck);
  }

  static bool _fits(int cells) => cells > 0 && cells <= 2000;
}

class Fragments {
  static const _header = 10;

  static const _ipv6MinimumMtu = 1280;
  static const _payload = _ipv6MinimumMtu - 48 - 8 - AesOcb.tagLength - 4 - _header;

  int _nextId = 0;

  List<Uint8List> split(Uint8List message) {
    final id = _nextId++;
    final count = max(1, (message.length + _payload - 1) ~/ _payload);
    return [
      for (var i = 0; i < count; i++)
        () {
          final part = Uint8List.sublistView(message, i * _payload, min(message.length, (i + 1) * _payload));
          final out = Uint8List(_header + part.length)..setRange(_header, _header + part.length, part);
          out.buffer.asByteData()
            ..setInt64(0, id)
            ..setUint16(8, i | (i == count - 1 ? 0x8000 : 0));
          return out;
        }(),
    ];
  }

  int? _id;
  int? _count;
  final _parts = <int, Uint8List>{};

  Uint8List? join(Uint8List fragment) {
    if (fragment.length < _header) return null;
    final header = ByteData.sublistView(fragment);
    final id = header.getInt64(0);
    if (_id != id) {
      if (_id case final current? when id < current) return null;
      _id = id;
      _count = null;
      _parts.clear();
    }
    final place = header.getUint16(8);
    final number = place & 0x7fff;
    _parts[number] = Uint8List.sublistView(fragment, _header);
    if (place & 0x8000 != 0) _count = number + 1;
    if (_parts.length != _count) return null;
    final message = BytesBuilder();
    for (var i = 0; i < _count!; i++) {
      message.add(_parts[i]!);
    }
    _parts.clear();
    _count = null;
    return message.takeBytes();
  }
}

class Packet {
  const Packet({required this.sequence, required this.timestamp, required this.reply, required this.payload});

  final int sequence;
  final int timestamp;

  final int? reply;
  final Uint8List payload;

  static const _noReply = 0xffff;

  static const _fromServer = 1 << 63;

  Uint8List seal(AesOcb ocb) {
    final plain = Uint8List(4 + payload.length)..setRange(4, 4 + payload.length, payload);
    plain.buffer.asByteData()
      ..setUint16(0, timestamp)
      ..setUint16(2, reply ?? _noReply);
    final nonce = Uint8List(AesOcb.nonceLength)..buffer.asByteData().setInt64(4, sequence);
    return Uint8List.fromList([...nonce.skip(4), ...ocb.seal(nonce, plain)]);
  }

  static Packet? open(AesOcb ocb, Uint8List datagram) {
    if (datagram.length < 8 + 4 + AesOcb.tagLength) return null;
    final head = ByteData.sublistView(datagram).getInt64(0);
    if (head & _fromServer == 0) return null;
    final nonce = Uint8List(AesOcb.nonceLength)..setRange(4, AesOcb.nonceLength, datagram);
    final plain = ocb.open(nonce, Uint8List.sublistView(datagram, 8));
    if (plain == null) return null;
    final fields = ByteData.sublistView(plain);
    final reply = fields.getUint16(2);
    return Packet(
      sequence: head & ~_fromServer,
      timestamp: fields.getUint16(0),
      reply: reply == _noReply ? null : reply,
      payload: Uint8List.sublistView(plain, 4),
    );
  }
}
