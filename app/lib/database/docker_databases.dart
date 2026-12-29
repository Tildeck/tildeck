import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';

import '../ssh/containers.dart';
import 'database_connection.dart';
import 'database_kind.dart';

typedef ContainerSettings = ({List<String> addresses, int port, String username, String password, String database});

enum DockerTrouble { notAllowed, elsewhere, failed }

class DockerException implements Exception {
  const DockerException(this.trouble, [this.message = '']);

  final DockerTrouble trouble;
  final String message;
}

class DockerDatabases {
  DockerDatabases(this._run);

  final Future<SSHRunResult> Function(String command) _run;
  var _access = DockerAccess.direct;

  Future<List<ServerContainer>> find() async {
    final (exitCode, lines) = await _askAsEither(containerList);
    final hasNoDocker = exitCode != 0 && lines.isEmpty;
    if (hasNoDocker) return const [];
    if (exitCode != 0) throw _failure(lines);
    await _requireThisServer();
    return [
      for (final container in parseContainers(lines))
        if (container.database != null && _isUp(container)) container,
    ]..sort((a, b) => a.name.compareTo(b.name));
  }

  static bool _isUp(ServerContainer container) =>
      const {ContainerState.running, ContainerState.unhealthy}.contains(container.state);

  static const _ownSockets = {'unix:///var/run/docker.sock', 'unix:///run/docker.sock'};

  Future<void> _requireThisServer() async {
    final (exitCode, lines) = await _ask(const ['context', 'inspect', '--format', '{{.Endpoints.docker.Host}}']);
    if (exitCode != 0) throw _failure(lines);
    if (!_ownSockets.contains(lines.lastOrNull)) throw const DockerException(DockerTrouble.elsewhere);
  }

  Future<ContainerSettings> settingsOf(ServerContainer container) async {
    final kind = container.database!;
    final (exitCode, lines) = await _askAsEither(['inspect', '--format', _settingsFormat(kind), container.id]);
    if (exitCode != 0) throw _failure(lines.where((line) => !line.startsWith(_variable)));
    await _requireThisServer();
    final variables = <String, String>{};
    final addresses = <String>[];
    for (final line in lines) {
      if (line.startsWith(_variable)) {
        final [name, ...value] = (jsonDecode(line.substring(_variable.length)) as String).split('=');
        variables[name] = value.join('=');
      } else if (line.startsWith(_address) && line.length > _address.length) {
        addresses.add(line.substring(_address.length));
      } else if (line == '${_network}host') {
        addresses.add('127.0.0.1');
      }
    }
    String first(List<String> names) =>
        names.map((name) => variables[name] ?? '').firstWhere((value) => value.isNotEmpty, orElse: () => '');
    final (:username, :password, :database) = _signInOf(kind, first);
    return (
      addresses: addresses,
      port: int.tryParse(first(const ['PGPORT', 'MYSQL_TCP_PORT', 'MSSQL_TCP_PORT'])) ?? kind.port,
      username: username,
      password: password,
      database: database,
    );
  }

  static DatabaseSignIn _signInOf(DatabaseKind kind, String Function(List<String> names) first) {
    switch (kind) {
      case DatabaseKind.postgres:
        final username = first(const ['POSTGRES_USER']);
        final database = first(const ['POSTGRES_DB']);
        final owner = username.isEmpty ? kind.superuser : username;
        return (
          username: owner,
          password: first(const ['POSTGRES_PASSWORD']),
          database: database.isEmpty ? owner : database,
        );
      case DatabaseKind.mysql:
        final username = first(const ['MARIADB_USER', 'MYSQL_USER']);
        final database = first(const ['MARIADB_DATABASE', 'MYSQL_DATABASE']);
        final isRoot = username.isEmpty || username == kind.superuser;
        return (
          username: isRoot ? kind.superuser : username,
          password: first(
            isRoot
                ? const ['MARIADB_ROOT_PASSWORD', 'MYSQL_ROOT_PASSWORD']
                : const ['MARIADB_PASSWORD', 'MYSQL_PASSWORD'],
          ),
          database: database.isEmpty ? kind.ownDatabase : database,
        );
      case DatabaseKind.mssql:
        return (
          username: kind.superuser,
          password: first(const ['MSSQL_SA_PASSWORD', 'SA_PASSWORD']),
          database: kind.ownDatabase,
        );
    }
  }

  static const _variable = 'variable ';
  static const _address = 'address ';
  static const _network = 'network ';

  static List<String> _variablesOf(DatabaseKind kind) => switch (kind) {
    DatabaseKind.postgres => const ['POSTGRES_USER', 'POSTGRES_DB', 'PGPORT', 'POSTGRES_PASSWORD'],
    DatabaseKind.mysql => const [
      ...['MARIADB_USER', 'MARIADB_DATABASE', 'MARIADB_PASSWORD', 'MARIADB_ROOT_PASSWORD'],
      ...['MYSQL_USER', 'MYSQL_DATABASE', 'MYSQL_PASSWORD', 'MYSQL_ROOT_PASSWORD', 'MYSQL_TCP_PORT'],
    ],
    DatabaseKind.mssql => const ['SA_PASSWORD', 'MSSQL_TCP_PORT', 'MSSQL_SA_PASSWORD'],
  };

  static String _settingsFormat(DatabaseKind kind) {
    final known = _variablesOf(kind).map((name) => '"$name"').join(' ');
    return '{{range .Config.Env}}{{if eq (index (split . "=") 0) $known}}{{println "variable" (json .)}}{{end}}{{end}}'
        '{{range .NetworkSettings.Networks}}{{println "address" .IPAddress}}{{end}}'
        '{{println "network" .HostConfig.NetworkMode}}';
  }

  Future<(int?, List<String>)> _askAsEither(List<String> arguments) async {
    final (exitCode, lines) = await _ask(arguments);
    if (exitCode == 0 || _access == DockerAccess.sudo || !dockerRefused(lines)) return (exitCode, lines);
    _access = DockerAccess.sudo;
    return _ask(arguments);
  }

  Future<(int?, List<String>)> _ask(List<String> arguments) async {
    final answer = await _run(dockerCommand(_access, arguments)).timeout(_patience);
    return (answer.exitCode, _linesOf(answer));
  }

  static const _patience = Duration(seconds: 15);

  static List<String> _linesOf(SSHRunResult answer) => [
    for (final line in const LineSplitter().convert(utf8.decode(answer.output, allowMalformed: true)))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  DockerException _failure(Iterable<String> lines) => _access == DockerAccess.sudo && sudoRefused(lines)
      ? const DockerException(DockerTrouble.notAllowed)
      : DockerException(DockerTrouble.failed, dockerMessage(lines));
}
