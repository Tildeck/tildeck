import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

const _ok = 0, _row = 100, _done = 101;
const _readOnly = 0x1, _pathIsUri = 0x40;
const _integer = 1;

List<List<Object>> sqliteRows(String path, String query) => using((arena) {
  final sqlite = DynamicLibrary.open(Platform.isWindows ? 'winsqlite3.dll' : 'libsqlite3.so.0');
  final open = sqlite
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<Pointer<Void>>, Int32, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Pointer<Void>>, int, Pointer<Utf8>)
      >('sqlite3_open_v2');
  final prepare = sqlite
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Utf8>, Int32, Pointer<Pointer<Void>>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Pointer<Void>>, Pointer<Void>)
      >('sqlite3_prepare_v2');
  int Function(Pointer<Void>) ofHandle(String name) =>
      sqlite.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(name);
  int Function(Pointer<Void>, int) ofColumn(String name) =>
      sqlite.lookupFunction<Int32 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(name);
  final step = ofHandle('sqlite3_step'), columns = ofHandle('sqlite3_column_count');
  final type = ofColumn('sqlite3_column_type'), size = ofColumn('sqlite3_column_bytes');
  final number = sqlite.lookupFunction<Int64 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
    'sqlite3_column_int64',
  );
  final blob = sqlite
      .lookupFunction<Pointer<Uint8> Function(Pointer<Void>, Int32), Pointer<Uint8> Function(Pointer<Void>, int)>(
        'sqlite3_column_blob',
      );

  void require(int result, int wanted) {
    if (result != wanted) throw FormatException('SQLite answered $result');
  }

  Object value(Pointer<Void> statement, int column) {
    if (type(statement, column) == _integer) return number(statement, column);
    final start = blob(statement, column);
    return start == nullptr ? Uint8List(0) : Uint8List.fromList(start.asTypedList(size(statement, column)));
  }

  final database = arena<Pointer<Void>>(), statement = arena<Pointer<Void>>();
  final uri = Uri.file(File(path).absolute.path).replace(query: 'immutable=1').toString();
  try {
    require(open(uri.toNativeUtf8(allocator: arena), database, _readOnly | _pathIsUri, nullptr), _ok);
    require(prepare(database.value, query.toNativeUtf8(allocator: arena), -1, statement, nullptr), _ok);
    final rows = <List<Object>>[];
    var result = step(statement.value);
    for (; result == _row; result = step(statement.value)) {
      rows.add([for (var i = 0; i < columns(statement.value); i++) value(statement.value, i)]);
    }
    require(result, _done);
    return rows;
  } finally {
    ofHandle('sqlite3_finalize')(statement.value);
    ofHandle('sqlite3_close')(database.value);
  }
});
