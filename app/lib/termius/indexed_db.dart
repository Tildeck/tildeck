import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZstdDecoder;

import 'byte_reader.dart';
import 'idb_value.dart';
import 'leveldb.dart';
import 'snappy.dart';
import 'sqlite_rows.dart';

typedef StoredRow = ({int key, Map<String, Object?>? fields});
typedef StoredRows = Map<String, List<StoredRow>>;

StoredRows readIndexedDb(String folder, {required String mustHave, required Set<String> stores}) {
  final databases = Directory('$folder/file__0');
  if (databases.existsSync()) {
    final rows = _inSqlite(databases, stores);
    if (rows.containsKey(mustHave)) return rows;
  }
  return _inLevelDb('$folder/file__0.indexeddb.leveldb', stores);
}

StoredRow _row(int key, Uint8List Function() value) {
  Object? fields;
  try {
    fields = readIdbValue(value());
  } on FormatException {
    fields = null;
  }
  return (key: key, fields: fields is Map<String, Object?> ? fields : null);
}

StoredRows _inSqlite(Directory folder, Set<String> stores) {
  final files = folder.listSync().whereType<File>().toList();
  if (files.any((file) => file.path.endsWith('-wal') && file.lengthSync() > 0)) {
    throw const FormatException('the databases are open');
  }
  final rows = <String, List<StoredRow>>{};
  for (final file in files) {
    if (file.uri.pathSegments.last.contains(RegExp(r'[-.]'))) continue;
    for (final [id as int, name as Uint8List] in sqliteRows(file.path, 'SELECT id, name FROM object_stores')) {
      final store = utf16Text(name, Endian.little);
      if (!stores.contains(store)) continue;
      final records = sqliteRows(
        file.path,
        'SELECT key, compression_type, value FROM records WHERE object_store_id = $id ORDER BY key',
      );
      rows[store] = [
        for (final [key as Uint8List, compression as int, value as Uint8List] in records)
          if (_sqliteNumber(key) case final number?) _row(number, () => _unpacked(compression, value)),
      ];
    }
  }
  return rows;
}

Uint8List _unpacked(int compression, Uint8List value) => switch (compression) {
  0 => value,
  1 => Uint8List.fromList(ZstdDecoder().decodeBytes(value)),
  2 => unSnappy(value),
  _ => throw FormatException('unknown compression $compression'),
};

int? _sqliteNumber(Uint8List key) {
  const numberKey = 0x10, signBit = 0x80;
  if (key.isEmpty || key.length > 9 || key.first != numberKey) return null;
  final number = Uint8List(8)..setAll(0, key.skip(1));
  number[0] ^= signBit;
  return _whole(ByteData.sublistView(number).getFloat64(0));
}

int _whole(double key) => key.isFinite ? key.toInt() : throw const FormatException('a key that is not a number');

StoredRows _inLevelDb(String folder, Set<String> stores) {
  const storeRecord = 50, nameOfStore = 0, dataIndex = 1, numberKey = 3;
  final records = {
    for (final MapEntry(:key, :value) in readLevelDb(folder).entries) _LevelDbPlace(levelDbKeyBytes(key)): value,
  };
  final names = <(int, int), String>{};
  for (final MapEntry(key: place, :value) in records.entries) {
    final rest = ByteReader(place.rest);
    if (place.database == 0 || place.store != 0 || place.index != 0 || rest.byte() != storeRecord) continue;
    final store = rest.varint();
    if (rest.byte() == nameOfStore) names[(place.database, store)] = utf16Text(value, Endian.big);
  }
  final rows = <String, List<StoredRow>>{
    for (final name in names.values)
      if (stores.contains(name)) name: [],
  };
  for (final MapEntry(key: place, :value) in records.entries) {
    final kept = rows[names[(place.database, place.store)]];
    if (kept == null || place.index != dataIndex) continue;
    final rest = ByteReader(place.rest);
    if (rest.byte() != numberKey) continue;
    kept.add(
      _row(_whole(rest.littleEndianDouble()), () {
        final version = ByteReader(value)..varint();
        return Uint8List.sublistView(value, version.position);
      }),
    );
  }
  for (final kept in rows.values) {
    kept.sort((a, b) => a.key.compareTo(b.key));
  }
  return rows;
}

class _LevelDbPlace {
  factory _LevelDbPlace(Uint8List key) {
    final input = ByteReader(key);
    final sizes = input.byte();
    return _LevelDbPlace._(
      input.littleEndian((sizes >> 5) + 1),
      input.littleEndian(((sizes >> 2) & 7) + 1),
      input.littleEndian((sizes & 3) + 1),
      Uint8List.sublistView(key, input.position),
    );
  }

  _LevelDbPlace._(this.database, this.store, this.index, this.rest);

  final int database, store, index;
  final Uint8List rest;
}
