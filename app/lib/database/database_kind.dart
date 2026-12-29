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
    final name = image.split('@').first.split('/').last.split(':').first;
    return values
        .where((kind) => kind.images.contains(name) || RegExp('\\b${kind.port}/tcp').hasMatch(ports))
        .firstOrNull;
  }
}
