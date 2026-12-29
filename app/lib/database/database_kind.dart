enum DatabaseKind {
  postgres(
    title: 'PostgreSQL',
    port: 5432,
    superuser: 'postgres',
    images: {'postgres', 'postgresql', 'postgis', 'pgvector', 'timescaledb', 'timescaledb-ha'},
  );

  const DatabaseKind({required this.title, required this.port, required this.superuser, required this.images});

  final String title;
  final int port;
  final String superuser;
  final Set<String> images;

  static DatabaseKind? ofContainer({required String image, required String ports}) {
    final name = image.split('@').first.split('/').last.split(':').first;
    return values
        .where((kind) => kind.images.contains(name) || RegExp('\\b${kind.port}/tcp').hasMatch(ports))
        .firstOrNull;
  }
}
