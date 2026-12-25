import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show SecureKey;

import '../vault/vault_crypto.dart';

const largestLogChunk = 64 * 1024;
const _lengthBytes = 4, _nonceBytes = 24, _tagBytes = 16;

class DamagedLog implements Exception {
  const DamagedLog();
}

class LogWriter {
  LogWriter._(this._file, this._crypto, this._key, this._id);

  static Future<LogWriter> create(File file, VaultCrypto crypto, SecureKey key, String id) async =>
      LogWriter._(await file.open(mode: FileMode.write), crypto, key, id);

  final RandomAccessFile _file;
  final VaultCrypto _crypto;
  final SecureKey _key;
  final String _id;
  var _length = 0;
  var _chunks = 0;

  bool get isEmpty => _length == 0;

  Future<void> add(Uint8List text) async {
    for (var at = 0; at < text.length; at += largestLogChunk) {
      await _addChunk(Uint8List.sublistView(text, at, min(at + largestLogChunk, text.length)));
    }
  }

  Future<void> _addChunk(Uint8List chunk) async {
    final Sealed(:nonce, :ciphertext) = _crypto.sealLogChunk(_key, _id, _chunks, chunk);
    final length = ByteData(_lengthBytes)..setUint32(0, ciphertext.length, Endian.little);
    final frame =
        (BytesBuilder(copy: false)
              ..add(length.buffer.asUint8List())
              ..add(nonce)
              ..add(ciphertext))
            .takeBytes();
    try {
      await _file.setPosition(_length);
      await _file.writeFrom(frame);
    } on FileSystemException {
      await _file.truncate(_length).then((_) {}, onError: (_) {});
      rethrow;
    }
    _length += frame.length;
    _chunks++;
  }

  Future<void> close({bool flush = false}) async {
    try {
      if (flush) await _file.flush();
    } finally {
      await _file.close();
    }
  }
}

typedef _Chunk = ({int index, Sealed sealed});

Stream<Uint8List> openLogFile(File file, VaultCrypto crypto, SecureKey key, String id) async* {
  await for (final chunk in _chunksOf(file)) {
    yield _open(crypto, key, id, chunk);
  }
}

Future<({Uint8List text, bool cut, bool damaged})> openEndOfLogFile(
  File file,
  VaultCrypto crypto,
  SecureKey key,
  String id, {
  required int atLeast,
}) async {
  final held = Queue<_Chunk>();
  var bytes = 0, cut = false, damaged = false;
  final text = BytesBuilder(copy: false);
  try {
    await for (final chunk in _chunksOf(file)) {
      held.add(chunk);
      bytes += _textBytes(chunk);
      while (bytes - _textBytes(held.first) >= atLeast) {
        bytes -= _textBytes(held.removeFirst());
        cut = true;
      }
    }
  } on DamagedLog {
    damaged = true;
  }
  try {
    for (final chunk in held) {
      text.add(_open(crypto, key, id, chunk));
    }
  } on DamagedLog {
    damaged = true;
  }
  return (text: text.takeBytes(), cut: cut, damaged: damaged);
}

int _textBytes(_Chunk chunk) => chunk.sealed.ciphertext.length - _tagBytes;

Uint8List _open(VaultCrypto crypto, SecureKey key, String id, _Chunk chunk) {
  try {
    return crypto.openLogChunk(key, id, chunk.index, chunk.sealed);
  } on DecryptionFailed {
    throw const DamagedLog();
  }
}

Stream<_Chunk> _chunksOf(File file) async* {
  final input = _Blocks(await file.open());
  try {
    for (var index = 0; ; index++) {
      final header = await input.take(_lengthBytes);
      if (header == null) return;
      final length = ByteData.sublistView(header).getUint32(0, Endian.little);
      if (length <= _tagBytes || length > largestLogChunk + _tagBytes) throw const DamagedLog();
      final frame = await input.take(_nonceBytes + length);
      if (frame == null) return;
      yield (
        index: index,
        sealed: Sealed(Uint8List.sublistView(frame, 0, _nonceBytes), Uint8List.sublistView(frame, _nonceBytes)),
      );
    }
  } finally {
    await input.file.close();
  }
}

class _Blocks {
  _Blocks(this.file);

  final RandomAccessFile file;
  static const _size = 256 * 1024;
  var _block = Uint8List(0);
  var _at = 0;

  Future<Uint8List?> take(int count) async {
    if (_block.length - _at < count) {
      final rest = Uint8List.sublistView(_block, _at), more = await file.read(_size);
      _block = Uint8List(rest.length + more.length)
        ..setAll(0, rest)
        ..setAll(rest.length, more);
      _at = 0;
      if (_block.length < count) return null;
    }
    final taken = Uint8List.sublistView(_block, _at, _at + count);
    _at += count;
    return taken;
  }
}
