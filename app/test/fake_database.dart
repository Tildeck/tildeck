import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:tildeck/database/database_access.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/database/docker_databases.dart';
import 'package:tildeck/ssh/containers.dart';
import 'package:tildeck/ssh/server_link.dart';

import 'test_secrets.dart';

ServerContainer databaseContainer(
  String name, {
  String project = 'shop',
  String service = 'db',
  String number = '1',
  String? id,
  DatabaseKind kind = DatabaseKind.postgres,
}) => (
  id: id ?? name,
  name: name,
  project: project,
  service: service,
  number: number,
  database: kind,
  state: ContainerState.running,
);

SSHRunResult dockerAnswer(String text, {int exitCode = 0}) {
  final bytes = utf8.encode(text);
  return SSHRunResult(output: bytes, stdout: bytes, stderr: Uint8List(0), exitCode: exitCode, exitSignal: null);
}

class FakeDocker extends DockerDatabases {
  FakeDocker(this.running) : super((_) => throw StateError('no server'));

  List<ServerContainer> running;
  Object? problem;
  Completer<void>? gate;
  ContainerSettings settings = (
    addresses: ['172.18.0.3'],
    port: 5432,
    username: 'shop',
    password: testSecret(),
    database: 'shop',
  );

  @override
  Future<List<ServerContainer>> find() async {
    await gate?.future;
    return problem == null ? running : throw problem!;
  }

  @override
  Future<ContainerSettings> settingsOf(ServerContainer container) async => settings;
}

class FakeServer {
  final docker = FakeDocker([databaseContainer('shop-db-1'), databaseContainer('blog-db', project: 'blog')]);
  final signIns = <DatabaseSignIn>[];
  final open = <FakeDatabase>[];
  Object? refusal;
  Future<void> Function()? whileConnecting;
  void Function(FakeDatabase database)? onOpen;

  late final link = ServerLink(
    shared: () async => throw StateError('no server'),
    own: (_) => throw StateError('no server'),
  );

  DatabaseAccess accessTo(ServerLink link, DockerDatabases docker, DatabasePlace place, DatabaseSignIn signIn) =>
      _FakeAccess(this, link, docker, place, signIn);
}

class _FakeAccess extends DatabaseAccess {
  const _FakeAccess(this.server, super.link, super.docker, super.place, super.signIn);

  final FakeServer server;

  @override
  DatabaseAccess to(String database) => _FakeAccess(server, link, docker, place, (
    username: signIn.username,
    password: signIn.password,
    database: database,
  ));

  @override
  Future<DatabaseConnection> connect() async {
    server.signIns.add(signIn);
    await server.whileConnecting?.call();
    if (server.refusal case final refusal?) throw refusal;
    final database = FakeDatabase(signIn.database);
    server.onOpen?.call(database);
    server.open.add(database);
    return database;
  }
}

const customers = (id: '1', schema: 'public', name: 'customers', kind: RelationKind.table);
const orders = (id: '2', schema: 'public', name: 'orders', kind: RelationKind.table);
const recentOrders = (id: '3', schema: 'reports', name: 'recent_orders', kind: RelationKind.view);

class FakeDatabase implements DatabaseConnection {
  FakeDatabase(this.database);

  String database;
  final _closed = Completer<void>();
  final asked = <({Relation relation, String filter, RowOrder? order, int offset})>[];
  final ran = <String>[];
  var stops = 0;
  int rowsInTable = 450;
  bool hasKey = true;
  Completer<void>? gate;
  Completer<void>? reading;
  void Function(RunOutput output)? answer;
  void Function()? whenAskedForState;

  @override
  bool inTransaction = false;
  @override
  bool isRunning = false;

  @override
  Future<void> get closed => _closed.future;
  @override
  bool get isOpen => !_closed.isCompleted;
  @override
  void close() {
    if (isOpen) _closed.complete();
    if (isRunning && !gate!.isCompleted) gate!.completeError(const DatabaseException(DatabaseProblem.cutOff));
  }

  @override
  Future<void> stop() async {
    stops++;
    if (isRunning && !gate!.isCompleted) gate!.complete();
  }

  @override
  Future<void> run(String sql, RunOutput output) async {
    ran.add(sql);
    answer?.call(output);
    if (gate == null) return;
    isRunning = true;
    await gate!.future.whenComplete(() => isRunning = false);
  }

  @override
  Future<String?> currentDatabase() async {
    whenAskedForState?.call();
    return database;
  }

  @override
  Future<List<String>> databases() async => ['blog', 'postgres', 'shop'];

  @override
  Future<List<Relation>> relations() async {
    await reading?.future;
    return [customers, orders, recentOrders];
  }

  @override
  Future<List<RelationColumn>> columnsOf(Relation relation) async => [
    (name: 'id', type: 'integer', required: true, isKey: hasKey),
    (name: 'name', type: 'text', required: true, isKey: false),
    (name: 'city', type: 'text', required: false, isKey: false),
    (name: 'total', type: 'numeric(10,2)', required: true, isKey: false),
    (name: 'created_at', type: 'timestamp with time zone', required: true, isKey: false),
  ];

  static const _names = ['Dana Levi', 'Omer Cohen', 'Noa Mizrahi', 'Ada Lovelace', 'Alan Turing'];
  static const _cities = ['Haifa', 'Tel Aviv', null, 'London', 'Jerusalem'];

  @override
  Future<ResultTable> rowsOf(
    Relation relation,
    List<RelationColumn> columns, {
    String filter = '',
    RowOrder? order,
    required int offset,
    required int count,
  }) async {
    asked.add((relation: relation, filter: filter, order: order, offset: offset));
    if (filter.contains('nothing')) throw const DatabaseException(DatabaseProblem.refused, 'column does not exist');
    return sampleRows(offset, (rowsInTable - offset).clamp(0, count));
  }

  static ResultTable sampleRows(int from, int count) {
    final table = ResultTable([
      (name: 'id', isNumber: true),
      (name: 'name', isNumber: false),
      (name: 'city', isNumber: false),
      (name: 'total', isNumber: true),
      (name: 'created_at', isNumber: false),
    ]);
    for (var i = from; i < from + count; i++) {
      table.rows.add([
        '${i + 1}',
        _names[i % 5],
        _cities[i % 5],
        '${(i * 37 % 900) + 12}.50',
        '2026-12-${(i % 28 + 1).toString().padLeft(2, '0')} 09:${(i % 60).toString().padLeft(2, '0')}:00+00',
      ]);
    }
    table.total = count;
    return table;
  }
}
