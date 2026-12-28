import 'dart:io';
import 'dart:typed_data';

import 'byte_reader.dart';
import 'snappy.dart';

typedef LevelDbKey = String;

LevelDbKey levelDbKey(Uint8List bytes) => String.fromCharCodes(bytes);

Uint8List levelDbKeyBytes(LevelDbKey key) => Uint8List.fromList(key.codeUnits);

Map<LevelDbKey, Uint8List> readLevelDb(String folder) {
  final (:tables, :oldestLog) = _currentFiles(folder);
  final newest = <LevelDbKey, ({int sequence, Uint8List? value})>{};
  void write(Uint8List key, int sequence, Uint8List? value) {
    newest.update(
      levelDbKey(key),
      (known) => known.sequence > sequence ? known : (sequence: sequence, value: value),
      ifAbsent: () => (sequence: sequence, value: value),
    );
  }

  for (final file in Directory(folder).listSync().whereType<File>()) {
    final name = RegExp(r'(\d+)\.(ldb|sst|log)$').firstMatch(file.path);
    if (name == null) continue;
    final number = int.parse(name[1]!);
    if (name[2] == 'log') {
      if (number >= oldestLog) _logRecords(file.readAsBytesSync()).forEach((batch) => _readBatch(batch, write));
    } else if (tables.remove(number)) {
      _readTable(file.readAsBytesSync(), write);
    }
  }
  if (tables.isNotEmpty) throw const FormatException('a table is missing');
  return {for (final MapEntry(:key, value: (sequence: _, :value)) in newest.entries) key: ?value};
}

typedef _Write = void Function(Uint8List key, int sequence, Uint8List? value);

({Set<int> tables, int oldestLog}) _currentFiles(String folder) {
  final manifest = File('$folder/CURRENT').readAsStringSync().trim();
  final tables = <int>{};
  var oldestLog = 0;
  for (final record in _logRecords(File('$folder/$manifest').readAsBytesSync())) {
    final edit = ByteReader(record);
    void skipText() => edit.take(edit.varint());
    while (!edit.isAtEnd) {
      switch (edit.varint()) {
        case 1:
          skipText();
        case 2:
          oldestLog = edit.varint();
        case 3 || 4 || 9:
          edit.varint();
        case 5:
          edit.varint();
          skipText();
        case 6:
          edit.varint();
          tables.remove(edit.varint());
        case 7:
          edit.varint();
          tables.add(edit.varint());
          edit.varint();
          skipText();
          skipText();
        case final tag:
          throw FormatException('unknown manifest tag $tag');
      }
    }
  }
  return (tables: tables, oldestLog: oldestLog);
}

const _logBlock = 32768, _logHeader = 7;

Iterable<Uint8List> _logRecords(Uint8List log) sync* {
  final parts = BytesBuilder();
  for (var at = 0; at + _logHeader <= log.length;) {
    final leftInBlock = _logBlock - at % _logBlock;
    final length = log[at + 4] | log[at + 5] << 8;
    final kind = leftInBlock < _logHeader ? 0 : log[at + 6];
    if (kind == 0) {
      at += leftInBlock;
      continue;
    }
    final start = at + _logHeader;
    at = start + length;
    if (at > log.length) return;
    if (kind <= 2) parts.clear();
    parts.add(Uint8List.sublistView(log, start, at));
    if (kind == 1 || kind == 4) yield parts.takeBytes();
  }
}

void _readBatch(Uint8List batch, _Write write) {
  final input = ByteReader(batch);
  final first = input.littleEndian(8), count = input.littleEndian(4);
  for (var i = 0; i < count; i++) {
    final isValue = input.byte() == 1;
    final key = input.take(input.varint());
    write(key, first + i, isValue ? input.take(input.varint()) : null);
  }
}

const _footer = 48;
const _tableMagic = [0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb];

void _readTable(Uint8List table, _Write write) {
  if (table.length < _footer) throw const FormatException('a table without a footer');
  final footer = ByteReader(table, table.length - _footer)
    ..varint()
    ..varint();
  for (final (i, part) in table.sublist(table.length - _tableMagic.length).indexed) {
    if (part != _tableMagic[i]) throw const FormatException('not a table');
  }
  _blockAt(table, footer).entries((_, place) {
    _blockAt(table, ByteReader(place)).entries((key, value) {
      final trailer = ByteReader(key, key.length - 8).littleEndian(8);
      final isValue = trailer & 0xff == 1;
      write(Uint8List.sublistView(key, 0, key.length - 8), trailer >>> 8, isValue ? value : null);
    });
  });
}

_Block _blockAt(Uint8List table, ByteReader place) {
  final input = ByteReader(table, place.varint());
  final content = input.take(place.varint());
  return _Block(input.byte() == 0 ? content : unSnappy(content));
}

class _Block {
  _Block(this.content);

  final Uint8List content;

  void entries(void Function(Uint8List key, Uint8List value) each) {
    final restarts = ByteReader(content, content.length - 4).littleEndian(4);
    final input = ByteReader(Uint8List.sublistView(content, 0, content.length - 4 * (restarts + 1)));
    var key = Uint8List(0);
    while (!input.isAtEnd) {
      final shared = input.varint(), own = input.varint(), length = input.varint();
      key = Uint8List.fromList([...key.take(shared), ...input.take(own)]);
      each(key, input.take(length));
    }
  }
}
