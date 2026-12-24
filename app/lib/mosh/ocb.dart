import 'dart:typed_data';

import 'package:pointycastle/export.dart';

class AesOcb {
  AesOcb(Uint8List key)
    : assert(key.length == 16),
      _encrypt = AESEngine()..init(true, KeyParameter(key)),
      _decrypt = AESEngine()..init(false, KeyParameter(key)) {
    _lStar = _aes(_encrypt, Uint8List(_block));
    _lDollar = _double(_lStar);
    _l.add(_double(_lDollar));
  }

  static const nonceLength = 12;
  static const tagLength = 16;
  static const _block = 16;

  final AESEngine _encrypt;
  final AESEngine _decrypt;
  late final Uint8List _lStar;
  late final Uint8List _lDollar;
  final _l = <Uint8List>[];

  Uint8List seal(Uint8List nonce, Uint8List plaintext, {Uint8List? associatedData}) {
    final out = Uint8List(plaintext.length + tagLength);
    final tag = _crypt(nonce, plaintext, out, associatedData, sealing: true);
    out.setRange(plaintext.length, out.length, tag);
    return out;
  }

  Uint8List? open(Uint8List nonce, Uint8List sealed, {Uint8List? associatedData}) {
    final length = sealed.length - tagLength;
    if (length < 0) return null;
    final out = Uint8List(length);
    final tag = _crypt(nonce, Uint8List.sublistView(sealed, 0, length), out, associatedData, sealing: false);
    var difference = 0;
    for (var i = 0; i < tagLength; i++) {
      difference |= tag[i] ^ sealed[length + i];
    }
    return difference == 0 ? out : null;
  }

  Uint8List _crypt(
    Uint8List nonce,
    Uint8List input,
    Uint8List output,
    Uint8List? associatedData, {
    required bool sealing,
  }) {
    final offset = _firstOffset(nonce);
    final checksum = Uint8List(_block);
    final buffer = Uint8List(_block);
    final whole = input.length ~/ _block;
    for (var i = 0; i < whole; i++) {
      final at = i * _block;
      _xor(offset, _lAt(i + 1));
      for (var j = 0; j < _block; j++) {
        buffer[j] = input[at + j] ^ offset[j];
      }
      final block = _aes(sealing ? _encrypt : _decrypt, buffer);
      _xor(block, offset);
      output.setRange(at, at + _block, block);
      _xor(checksum, sealing ? Uint8List.sublistView(input, at, at + _block) : block);
    }
    final rest = whole * _block;
    if (rest < input.length) {
      _xor(offset, _lStar);
      final pad = _aes(_encrypt, offset);
      for (var i = rest; i < input.length; i++) {
        output[i] = input[i] ^ pad[i - rest];
        checksum[i - rest] ^= sealing ? input[i] : output[i];
      }
      checksum[input.length - rest] ^= 0x80;
    }
    _xor(checksum, offset);
    _xor(checksum, _lDollar);
    final tag = _aes(_encrypt, checksum);
    if (associatedData != null) _xor(tag, _hash(associatedData));
    return tag;
  }

  Uint8List _hash(Uint8List data) {
    final sum = Uint8List(_block);
    final offset = Uint8List(_block);
    final buffer = Uint8List(_block);
    final whole = data.length ~/ _block;
    for (var i = 0; i < whole; i++) {
      _xor(offset, _lAt(i + 1));
      buffer.setRange(0, _block, data, i * _block);
      _xor(buffer, offset);
      _xor(sum, _aes(_encrypt, buffer));
    }
    final rest = data.length - whole * _block;
    if (rest > 0) {
      _xor(offset, _lStar);
      buffer
        ..fillRange(0, _block, 0)
        ..setRange(0, rest, data, whole * _block);
      buffer[rest] = 0x80;
      _xor(buffer, offset);
      _xor(sum, _aes(_encrypt, buffer));
    }
    return sum;
  }

  Uint8List _firstOffset(Uint8List nonce) {
    assert(nonce.length == nonceLength);
    final block = Uint8List(_block)
      ..[3] = 1
      ..setRange(4, _block, nonce);
    final bottom = block[15] & 0x3f;
    block[15] &= 0xc0;
    final top = _aes(_encrypt, block);
    final stretch = Uint8List(24)..setRange(0, _block, top);
    for (var i = 0; i < 8; i++) {
      stretch[_block + i] = top[i] ^ top[i + 1];
    }
    final bytes = bottom ~/ 8;
    final bits = bottom % 8;
    final offset = Uint8List(_block);
    for (var i = 0; i < _block; i++) {
      offset[i] = (stretch[i + bytes] << bits) | (stretch[i + bytes + 1] >> (8 - bits));
    }
    return offset;
  }

  Uint8List _lAt(int block) {
    final zeros = (block & -block).bitLength - 1;
    while (_l.length <= zeros) {
      _l.add(_double(_l.last));
    }
    return _l[zeros];
  }

  static Uint8List _aes(AESEngine engine, Uint8List block) {
    final out = Uint8List(_block);
    engine.processBlock(block, 0, out, 0);
    return out;
  }

  static void _xor(Uint8List into, Uint8List other) {
    for (var i = 0; i < _block; i++) {
      into[i] ^= other[i];
    }
  }

  static Uint8List _double(Uint8List block) {
    final out = Uint8List(_block);
    for (var i = 0; i < _block; i++) {
      out[i] = (block[i] << 1) | (i + 1 < _block ? block[i + 1] >> 7 : 0);
    }
    if (block[0] & 0x80 != 0) out[15] ^= 0x87;
    return out;
  }
}
