import 'dart:async';

import 'package:flutter/foundation.dart';

import 'database_connection.dart';

enum LostWork { nothing, openTransaction, unknown }

class DatabaseEditor extends ChangeNotifier {
  DatabaseEditor(this._connect);

  final Future<DatabaseConnection> Function() _connect;

  DatabaseConnection? _connection;
  var _transactionWasOpen = false;
  var _disposed = false;
  Timer? _progress;

  String? database;
  RunOutput? output;
  Duration? took;
  bool running = false;
  bool stopping = false;
  Object? problem;
  LostWork? lost;

  bool get wasLost => lost != null;
  bool get isConnected => _connection?.isOpen ?? false;
  bool get inTransaction => _transactionWasOpen;

  static const _progressEvery = Duration(milliseconds: 250);

  Future<void> run(String sql) async {
    if (running || wasLost || sql.trim().isEmpty) return;
    final output = this.output = RunOutput();
    running = true;
    took = null;
    problem = null;
    _progress = Timer.periodic(_progressEvery, (_) => _changed());
    _changed();
    final clock = Stopwatch();
    try {
      final connection = _connection ??= await _open();
      if (stopping) return;
      clock.start();
      await connection.run(sql, output);
      _transactionWasOpen = connection.inTransaction;
      took = clock.elapsed;
      database = await connection.currentDatabase();
    } catch (e) {
      problem = e;
      if (clock.isRunning) _lose(LostWork.unknown);
    } finally {
      _progress?.cancel();
      running = false;
      stopping = false;
      _changed();
    }
  }

  Future<DatabaseConnection> _open() async {
    final connection = await _connect();
    if (_disposed) {
      connection.close();
      throw const DatabaseException(DatabaseProblem.disconnected);
    }
    connection.closed.whenComplete(() {
      if (!identical(connection, _connection) || running) return;
      problem = const DatabaseException(DatabaseProblem.cutOff);
      _lose(_transactionWasOpen ? LostWork.openTransaction : LostWork.nothing);
      _changed();
    }).ignore();
    return connection;
  }

  void _lose(LostWork work) {
    _connection?.close();
    _connection = null;
    database = null;
    lost = work;
    _transactionWasOpen = false;
  }

  Future<void> stop() async {
    if (!running || stopping) return;
    stopping = true;
    _changed();
    await _connection?.stop();
  }

  Future<void> reconnect() async {
    if (!wasLost || running) return;
    running = true;
    _changed();
    try {
      _connection = await _open();
      lost = null;
      problem = null;
    } catch (e) {
      problem = e;
    } finally {
      running = false;
      _changed();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _progress?.cancel();
    final connection = _connection;
    _connection = null;
    connection?.close();
    super.dispose();
  }
}
