enum DatabaseKind {
  postgres(
    title: 'PostgreSQL',
    port: 5432,
    superuser: 'postgres',
    ownDatabase: 'postgres',
    images: {'postgres', 'postgresql', 'postgis', 'pgvector', 'timescaledb', 'timescaledb-ha'},
  ),
  mysql(
    title: 'MySQL / MariaDB',
    port: 3306,
    superuser: 'root',
    ownDatabase: 'mysql',
    images: {'mysql', 'mysql-server', 'mariadb', 'percona', 'percona-server'},
  ),
  mssql(
    title: 'Microsoft SQL Server',
    port: 1433,
    superuser: 'sa',
    ownDatabase: 'master',
    images: {'mssql/server', 'mssql/rhel/server', 'azure-sql-edge'},
  );

  const DatabaseKind({
    required this.title,
    required this.port,
    required this.superuser,
    required this.ownDatabase,
    required this.images,
  });

  final String title;
  final int port;
  final String superuser;
  final String ownDatabase;
  final Set<String> images;

  static DatabaseKind? ofContainer({required String image, required String ports}) {
    final name = '/${image.split('@').first.replaceFirst(RegExp(r':[^/]*$'), '')}';
    return values
        .where(
          (kind) =>
              kind.images.any((known) => name.endsWith('/$known')) || RegExp('\\b${kind.port}/tcp').hasMatch(ports),
        )
        .firstOrNull;
  }
}
