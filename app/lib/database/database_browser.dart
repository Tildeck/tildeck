import 'package:flutter/foundation.dart';

import 'database_connection.dart';

typedef ShownRows = ({
  Relation relation,
  List<RelationColumn> columns,
  ResultTable rows,
  String filter,
  RowOrder? order,
  int offset,
  bool hasMore,
});

class DatabaseBrowser extends ChangeNotifier {
  DatabaseBrowser(this._connect);

  final Future<DatabaseConnection> Function() _connect;

  static const rowsInPage = 200;

  DatabaseConnection? _connection;
  var _request = 0;
  Future<void> _last = Future.value();
  var _disposed = false;

  List<Relation>? relations;
  List<String> databases = const [];
  Relation? chosen;
  ShownRows? shown;
  bool loading = false;
  Object? problem;

  bool get isConnected => _connection?.isOpen ?? false;

  Future<void> load() => _ask((connection, isCurrent) async {
    final found = await connection.relations();
    if (!isCurrent()) return null;
    final others = await connection.databases();
    return () {
      relations = found;
      databases = others;
    };
  });

  Future<void> show(Relation relation) {
    chosen = relation;
    if (shown?.relation != relation) shown = null;
    return _ask((connection, isCurrent) async {
      final columns = await connection.columnsOf(relation);
      if (!isCurrent()) return null;
      return _rows(connection, relation, columns);
    });
  }

  Future<void> refresh() => switch (chosen) {
    null => load(),
    final relation when shown == null => show(relation),
    _ => _again(offset: shown!.offset),
  };

  Future<void> filter(String filter) => _again(filter: filter);

  Future<void> sort(String column) => _again(
    order: switch (shown?.order) {
      (column: final sorted, descending: false) when sorted == column => (column: column, descending: true),
      (column: final sorted, descending: true) when sorted == column => null,
      _ => (column: column, descending: false),
    },
    keepsOrder: false,
  );

  Future<void> turnPage(int pages) => _again(offset: shown!.offset + pages * rowsInPage);

  bool get hasKey => shown?.columns.any((column) => column.isKey) ?? false;
  bool get mayGoBack => (shown?.offset ?? 0) > 0;
  bool get mayGoOn => hasKey && (shown?.hasMore ?? false);

  Future<void> _again({String? filter, RowOrder? order, bool keepsOrder = true, int offset = 0}) async {
    final shown = this.shown;
    if (shown == null) return;
    await _ask(
      (connection, _) => _rows(
        connection,
        shown.relation,
        shown.columns,
        filter: filter ?? shown.filter,
        order: keepsOrder ? shown.order : order,
        offset: offset,
      ),
    );
  }

  Future<VoidCallback> _rows(
    DatabaseConnection connection,
    Relation relation,
    List<RelationColumn> columns, {
    String filter = '',
    RowOrder? order,
    int offset = 0,
  }) async {
    final rows = await connection.rowsOf(
      relation,
      columns,
      filter: filter,
      order: order,
      offset: offset,
      count: rowsInPage + 1,
    );
    final hasMore = rows.rows.length > rowsInPage;
    if (hasMore) rows.rows.removeLast();
    return () => shown = (
      relation: relation,
      columns: columns,
      rows: rows,
      filter: filter,
      order: order,
      offset: offset,
      hasMore: hasMore,
    );
  }

  Future<void> _ask(Future<VoidCallback?> Function(DatabaseConnection connection, bool Function() isCurrent) work) {
    final request = ++_request;
    bool isCurrent() => request == _request && !_disposed;
    loading = true;
    problem = null;
    notifyListeners();
    _connection?.stop().ignore();
    return _last = _last.then((_) async {
      VoidCallback? show;
      Object? failure;
      try {
        if (!isCurrent()) return;
        final connection = isConnected ? _connection! : await _open();
        if (_disposed) return connection.close();
        if (!isCurrent()) return;
        show = await work(connection, isCurrent);
      } catch (e) {
        failure = e;
      }
      if (!isCurrent()) return;
      show?.call();
      problem = failure;
      loading = false;
      notifyListeners();
    });
  }

  Future<DatabaseConnection> _open() async {
    final connection = _connection = await _connect();
    connection.closed.whenComplete(() {
      if (!_disposed) notifyListeners();
    }).ignore();
    return connection;
  }

  @override
  void dispose() {
    _disposed = true;
    _connection?.close();
    super.dispose();
  }
}
