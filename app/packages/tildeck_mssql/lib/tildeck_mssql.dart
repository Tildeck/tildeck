@DefaultAsset('package:tildeck_mssql/tildeck_mssql.dart')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _Event = Void Function(Int32 kind, Pointer<Uint8> data, Int64 length);

@Native<Int64 Function(Pointer<NativeFunction<_Event>>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)>(
  symbol: 'TildeckMssqlOpen',
)
external int _open(
  Pointer<NativeFunction<_Event>> event,
  Pointer<Utf8> username,
  Pointer<Utf8> password,
  Pointer<Utf8> database,
);

@Native<Void Function(Int64, Pointer<Uint8>, Int32)>(symbol: 'TildeckMssqlReceive')
external void _receive(int id, Pointer<Uint8> data, int length);

@Native<Void Function(Int64, Pointer<Uint8>, Int32, Int64, Int64, Int64)>(symbol: 'TildeckMssqlRun')
external void _run(int id, Pointer<Uint8> sql, int length, int rows, int bytes, int bytesInCell);

@Native<Void Function(Int64)>(symbol: 'TildeckMssqlStop')
external void _stop(int id);

@Native<Void Function(Int64)>(symbol: 'TildeckMssqlClose')
external void _close(int id);

@Native<Void Function(Pointer<Uint8>)>(symbol: 'TildeckMssqlFree')
external void _free(Pointer<Uint8> data);

sealed class MssqlEvent {
  const MssqlEvent();
}

class MssqlColumns extends MssqlEvent {
  const MssqlColumns(this.columns);

  final List<({String name, bool isNumber})> columns;
}

class MssqlRow extends MssqlEvent {
  const MssqlRow(this.cells);

  final List<Uint8List?> cells;
}

class MssqlRowCount extends MssqlEvent {
  const MssqlRowCount(this.total, {required this.isWhole});

  final int total;
  final bool isWhole;
}

class MssqlAffected extends MssqlEvent {
  const MssqlAffected(this.rows);

  final int rows;
}

class MssqlMessage extends MssqlEvent {
  const MssqlMessage(this.text, {required this.isError});

  final String text;
  final bool isError;
}

class MssqlStopped extends MssqlEvent {
  const MssqlStopped();
}

class MssqlRefusal implements Exception {
  const MssqlRefusal(this.text, {required this.byServer});

  final String text;
  final bool byServer;

  @override
  String toString() => 'MssqlRefusal(byServer: $byServer)';
}

enum _Kind { send, opened, refused, columns, row, rowCount, endOfRows, affected, message, stopped, finished, closed }

class MssqlClient {
  MssqlClient(this._socket, {required String username, required String password, required String database}) {
    using((arena) {
      _id = _open(
        _events.nativeFunction,
        username.toNativeUtf8(allocator: arena),
        password.toNativeUtf8(allocator: arena),
        database.toNativeUtf8(allocator: arena),
      );
    });
    _incoming = _socket.listen(_received, onError: (_) => _ended(), onDone: _ended);
  }

  final Socket _socket;
  late final NativeCallable<_Event> _events = NativeCallable.listener(_heard);
  late final StreamSubscription<Uint8List> _incoming;
  late final int _id;
  final _opened = Completer<void>();
  final _closed = Completer<void>();
  Completer<bool>? _running;
  void Function(MssqlEvent event)? _listener;
  var _hasEnded = false;

  Future<void> get opened => _opened.future;
  Future<void> get closed => _closed.future;
  bool get isOpen => !_closed.isCompleted;

  static Pointer<Uint8> _copyOf(Uint8List data, Arena arena) =>
      arena<Uint8>(data.length)..asTypedList(data.length).setAll(0, data);

  void _received(Uint8List data) => using((arena) => _receive(_id, _copyOf(data, arena), data.length));

  void _ended() {
    if (!isOpen) return;
    _hasEnded = true;
    final isWaiting = !_opened.isCompleted || _running != null;
    isWaiting ? _receive(_id, nullptr, 0) : close();
  }

  Future<bool> run(
    String sql, {
    required int rows,
    required int bytes,
    required int bytesInCell,
    required void Function(MssqlEvent event) onEvent,
  }) {
    if (_running != null) throw StateError('a statement is still running');
    if (!isOpen) return Future.value(false);
    final running = _running = Completer();
    _listener = onEvent;
    final text = utf8.encode(sql);
    using((arena) => _run(_id, _copyOf(text, arena), text.length, rows, bytes, bytesInCell));
    return running.future;
  }

  void stop() => _stop(_id);

  void close() {
    if (!isOpen) return;
    _closed.complete();
    _incoming.cancel().ignore();
    _close(_id);
    _socket.destroy();
    if (!_opened.isCompleted) _opened.completeError(const MssqlRefusal('', byServer: false));
    _finish(false);
  }

  void _finish(bool usable) {
    final running = _running;
    _running = null;
    _listener = null;
    running?.complete(usable);
  }

  void _heard(int kind, Pointer<Uint8> address, int length) {
    final data = Uint8List.fromList(address.asTypedList(length));
    _free(address);
    switch (_Kind.values[kind]) {
      case _Kind.send:
        if (isOpen) _socket.add(data);
      case _Kind.opened:
        if (_hasEnded) close();
        if (!_opened.isCompleted) _opened.complete();
      case _Kind.refused:
        final {'text': String text, 'byServer': bool byServer} = _json(data) as Map<String, dynamic>;
        if (!_opened.isCompleted) _opened.completeError(MssqlRefusal(text, byServer: byServer));
        close();
      case _Kind.columns:
        _listener?.call(
          MssqlColumns([
            for (final {'name': String name, 'isNumber': bool isNumber}
                in (_json(data) as List).cast<Map<String, dynamic>>())
              (name: name, isNumber: isNumber),
          ]),
        );
      case _Kind.row:
        _listener?.call(MssqlRow(_cellsOf(data)));
      case _Kind.rowCount:
        _listener?.call(MssqlRowCount(_json(data) as int, isWhole: false));
      case _Kind.endOfRows:
        _listener?.call(MssqlRowCount(_json(data) as int, isWhole: true));
      case _Kind.affected:
        _listener?.call(MssqlAffected(_json(data) as int));
      case _Kind.message:
        final {'text': String text, 'isError': bool isError} = _json(data) as Map<String, dynamic>;
        _listener?.call(MssqlMessage(text, isError: isError));
      case _Kind.stopped:
        _listener?.call(const MssqlStopped());
      case _Kind.finished:
        _finish(data.single == 1 && !_hasEnded);
      case _Kind.closed:
        _events.close();
    }
  }

  static Object? _json(Uint8List data) => jsonDecode(utf8.decode(data));

  static const _bytesOfLength = 4;
  static const _null = 0xffffffff;

  static List<Uint8List?> _cellsOf(Uint8List row) {
    final lengths = ByteData.sublistView(row);
    final cells = <Uint8List?>[];
    for (var at = 0; at < row.length;) {
      final length = lengths.getUint32(at, Endian.little);
      at += _bytesOfLength;
      if (length == _null) {
        cells.add(null);
      } else {
        cells.add(Uint8List.sublistView(row, at, at += length));
      }
    }
    return cells;
  }
}
