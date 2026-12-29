import 'package:flutter/foundation.dart';

import 'database_connection.dart';

typedef ShownRows = ({
  Relation relation,
  List<RelationColumn> columns,
  ResultTable rows,
  RowOrder? order,
  int offset,
  bool hasMore,
});

typedef _Wanted = ({String filter, RowOrder? order, int offset});

class DatabaseBrowser extends ChangeNotifier {
  DatabaseBrowser(this._connect, [DatabaseConnection? first]) {
    if (first != null) _keep(first);
  }

  final Future<DatabaseConnection> Function() _connect;

  static const rowsInPage = 200;
  static const _Wanted _everything = (filter: '', order: null, offset: 0);

  DatabaseConnection? _connection;
  var _request = 0;
  Future<void> _last = Future.value();
  var _disposed = false;

  List<Relation>? relations;
  List<String> databases = const [];
  Relation? chosen;
  ShownRows? shown;
  _Wanted _wanted = _everything;
  bool loading = false;
  Object? problem;

  bool get isConnected => _connection?.isOpen ?? false;

  Future<void> load() {
    final relation = chosen;
    return _ask((connection, isCurrent) async {
      final found = await connection.relations();
      if (!isCurrent()) return null;
      final others = await connection.databases();
      if (!isCurrent()) return null;
      relations = found;
      databases = others;
      if (relation == null) return null;
      notifyListeners();
      return _readAgain(connection, relation, isCurrent);
    });
  }

  Future<void> show(Relation relation) {
    chosen = relation;
    if (shown?.relation != relation) {
      shown = null;
      _wanted = _everything;
    }
    return _ask((connection, isCurrent) => _readAgain(connection, relation, isCurrent));
  }

  Future<VoidCallback?> _readAgain(DatabaseConnection connection, Relation relation, bool Function() isCurrent) async {
    final columns = await connection.columnsOf(relation);
    if (!isCurrent()) return null;
    if (_wanted.order case final order? when !columns.any((column) => column.name == order.column)) {
      _wanted = (filter: _wanted.filter, order: null, offset: 0);
    }
    return _rows(connection, relation, columns, _wanted);
  }

  Future<void> refresh() => chosen == null ? load() : show(chosen!);

  void giveUp() {
    _request++;
    loading = false;
    notifyListeners();
  }

  String get wantedFilter => _wanted.filter;

  Future<void> filter(String filter) => _change((filter: filter, order: _wanted.order, offset: 0));

  Future<void> sort(String column) => _change((
    filter: _wanted.filter,
    order: switch (_wanted.order) {
      (column: final sorted, descending: false) when sorted == column => (column: column, descending: true),
      (column: final sorted, descending: true) when sorted == column => null,
      _ => (column: column, descending: false),
    },
    offset: 0,
  ));

  Future<void> turnPage(int pages) =>
      _change((filter: _wanted.filter, order: _wanted.order, offset: shown!.offset + pages * rowsInPage));

  bool get hasKey => shown?.columns.any((column) => column.isKey) ?? false;
  bool get mayGoBack => (shown?.offset ?? 0) > 0;
  bool get mayGoOn => hasKey && (shown?.hasMore ?? false);

  Future<void> _change(_Wanted wanted) async {
    final shown = this.shown;
    if (shown == null) return;
    _wanted = wanted;
    await _ask((connection, _) => _rows(connection, shown.relation, shown.columns, wanted));
  }

  Future<VoidCallback> _rows(
    DatabaseConnection connection,
    Relation relation,
    List<RelationColumn> columns,
    _Wanted wanted,
  ) async {
    final (:filter, :order, :offset) = wanted;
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
    return () =>
        shown = (relation: relation, columns: columns, rows: rows, order: order, offset: offset, hasMore: hasMore);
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
        final connection = isConnected ? _connection! : _keep(await _connect());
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

  DatabaseConnection _keep(DatabaseConnection connection) {
    _connection = connection;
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
