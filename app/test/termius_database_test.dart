import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/termius/idb_value.dart';
import 'package:tildeck/termius/indexed_db.dart';
import 'package:tildeck/termius/leveldb.dart';
import 'package:tildeck/termius/snappy.dart';

Future<String> databasesOf(String form) async {
  final folder = await Directory.systemTemp.createTemp('tildeck-termius');
  addTearDown(() => folder.delete(recursive: true));
  for (final file in ZipDecoder().decodeBytes(File('test/termius_databases.zip').readAsBytesSync())) {
    if (!file.name.startsWith('$form/')) continue;
    File('${folder.path}/${file.name.substring(form.length + 1)}')
      ..createSync(recursive: true)
      ..writeAsBytesSync(file.content);
  }
  return folder.path;
}

void main() {
  StoredRows read(String folder) =>
      readIndexedDb(folder, mustHave: 'hosts', stores: {'hosts', 'snippets', 'empty', 'absent'});

  for (final form in ['leveldb', 'sqlite']) {
    test('the $form databases of a browser give the rows as they are now', () async {
      final rows = read(await databasesOf(form));
      expect(rows.keys.toSet(), {'hosts', 'snippets', 'empty'});
      expect(rows['empty'], isEmpty);
      final hosts = {for (final (:key, :fields) in rows['hosts']!) key: fields!};
      expect(hosts.keys, [1, 2, 3], reason: 'the fourth was deleted');
      expect((hosts[1]!['label'], hosts[1]!['address'], hosts[1]!['ratio']), ('Web', 'web.example.com', 1.5));
      expect(hosts[1]!['ssh_config'], {'id': 7, 'local_id': 1});
      expect(hosts[1]!['shared'], isFalse);
      expect(hosts[1]!['group'], isNull);
      expect(hosts[2]!['label'], String.fromCharCodes([0x5e9, 0x5e8, 0x5ea]));
      expect((hosts[3]!['address'], hosts[3]!['status']), ('new.example.com', 'UPDATE_FAILED'));

      final snippet = rows['snippets']!.single.fields!;
      expect(snippet['script'], [for (var i = 0; i < 120; i++) 'line $i of a long script'].join('\n'));
      expect(snippet['tags'], ['a', 'b', 3, true, null, null]);
      expect((snippet['negative'], snippet['large'], snippet['when']), (-5, 5000000000, 1700000000000));
    });
  }

  test('databases that Termius still writes to are not read', () async {
    final folder = await databasesOf('sqlite');
    final database = Directory('$folder/file__0').listSync().first.path;
    File('$database-wal').writeAsBytesSync([1]);
    expect(() => read(folder), throwsFormatException);
    File('$database-wal').writeAsBytesSync([]);
    expect(read(folder)['hosts'], hasLength(3));
  });

  test('a LevelDB without one of its tables is not read as if it were whole', () async {
    final folder = await databasesOf('leveldb');
    File('$folder/file__0.indexeddb.leveldb/000005.ldb').deleteSync();
    expect(() => read(folder), throwsFormatException);
  });

  test('a damaged LevelDB is refused or read, and never breaks the reader', () async {
    final folder = await databasesOf('leveldb');
    final table = File('$folder/file__0.indexeddb.leveldb/000005.ldb');
    final whole = table.readAsBytesSync();
    var refused = 0;
    for (var at = 0; at < whole.length; at += 5) {
      table.writeAsBytesSync([...whole]..[at] ^= 0xff);
      try {
        read(folder);
      } on FormatException {
        refused++;
      }
    }
    expect(refused, greaterThan(0));
  });

  test('a table that is no longer in use does not bring old entries back', () async {
    final folder = await databasesOf('leveldb');
    final database = '$folder/file__0.indexeddb.leveldb';
    final before = readLevelDb(database).length;
    File('$database/000005.ldb').copySync('$database/000099.ldb');
    File('$database/000099.ldb').writeAsBytesSync([0], mode: FileMode.append);
    expect(readLevelDb(database), hasLength(before));
  });

  test('a write that was cut off at the end of the log is left out', () async {
    final folder = await databasesOf('leveldb');
    final log = File('$folder/file__0.indexeddb.leveldb/000009.log');
    log.writeAsBytesSync(log.readAsBytesSync().sublist(0, log.lengthSync() - 5));
    expect(read(folder)['hosts'], isNotEmpty);
  });

  group('Snappy', () {
    Uint8List bytes(List<int> values) => Uint8List.fromList(values);

    test('copies that overlap what they write repeat it', () {
      expect(ascii.decode(unSnappy(bytes([11, 2 << 2, ...ascii.encode('abc'), (4 << 2) | 1, 3]))), 'abcabcabcab');
      expect(ascii.decode(unSnappy(bytes([6, 0, 0x61, (4 << 2) | 2, 1, 0]))), 'aaaaaa');
    });

    test('damaged data is refused', () {
      for (final damaged in [
        [5, 2 << 2, 0x61],
        [5, 0, 0x61],
        [5, 0, 0x61, (3 << 2) | 1, 9],
        [1, 2 << 2, 0x61, 0x62, 0x63],
      ]) {
        expect(() => unSnappy(bytes(damaged)), throwsFormatException);
      }
    });
  });

  group('stored values', () {
    Uint8List value(List<int> body) =>
        Uint8List.fromList([0xff, 0x15, 0xfe, ...List.filled(12, 0), 0xff, 0x0f, ...body]);
    List<int> text(String text) => [0x22, text.length, ...ascii.encode(text)];

    test('an object that is used twice is the same object', () {
      final shared = [0x6f, ...text('a'), 0x49, 2, 0x7b, 1];
      final read = readIdbValue(value([0x6f, ...text('x'), ...shared, ...text('y'), 0x5e, 1, 0x7b, 2]))!;
      expect(read, {
        'x': {'a': 1},
        'y': {'a': 1},
      });
    });

    test('a value kept in a file of its own, of an unknown kind, or cut off is refused', () {
      for (final unreadable in [
        [0xff, 0x11, 0x01, 1, 2],
        value([0x7a, 1]),
        value([0x6f, ...text('a')]),
      ]) {
        expect(() => readIdbValue(Uint8List.fromList(unreadable)), throwsFormatException);
      }
    });
  });
}
