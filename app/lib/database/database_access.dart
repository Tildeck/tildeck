import '../ssh/containers.dart';
import '../ssh/server_link.dart';
import 'channel_socket.dart';
import 'database_connection.dart';
import 'database_kind.dart';
import 'docker_databases.dart';
import 'mssql_connection.dart';
import 'mysql_connection.dart';
import 'postgres_connection.dart';

typedef DatabasePlace = ({DatabaseKind kind, ServerContainer? container, int port});

class DatabaseAccess {
  const DatabaseAccess(this.link, this.docker, this.place, this.signIn);

  final ServerLink link;
  final DockerDatabases docker;
  final DatabasePlace place;
  final DatabaseSignIn signIn;

  DatabaseAccess to(String database) =>
      DatabaseAccess(link, docker, place, (username: signIn.username, password: signIn.password, database: database));

  Future<DatabaseConnection> connect() async {
    final addresses = switch (place.container) {
      null => const ['localhost'],
      final container => (await docker.settingsOf(container)).addresses,
    };
    if (addresses.isEmpty) throw const DatabaseException(DatabaseProblem.noAddress);
    late DatabaseException unreachable;
    for (final address in addresses) {
      Future<ChannelSocket> dial() async => dialThrough(await link.client(), address, place.port);
      final ChannelSocket socket;
      try {
        socket = await dial();
      } on DatabaseException catch (e) {
        if (!const {DatabaseProblem.unreachable, DatabaseProblem.timeout}.contains(e.problem)) rethrow;
        unreachable = e;
        continue;
      }
      return switch (place.kind) {
        DatabaseKind.postgres => PostgresConnection.open(socket, dial, signIn),
        DatabaseKind.mysql => MysqlConnection.open(socket, dial, signIn),
        DatabaseKind.mssql => MssqlConnection.open(socket, signIn),
      };
    }
    throw unreachable;
  }
}
