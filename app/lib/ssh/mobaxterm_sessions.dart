import '../vault/imported_host.dart';

final _session = RegExp(r'^([^=]+)=\s*#\d+#(\d+)%(.*)$');

bool looksLikeMobaXterm(String text) =>
    RegExp(r'^\[Bookmarks(_\d+)?\]\s*$', multiLine: true).hasMatch(text) &&
    text.split(RegExp(r'\r?\n')).any((l) => _session.hasMatch(l.trim()));

ImportFound parseMobaXterm(String text) {
  const ssh = '0';
  const telnet = '1';
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  final names = UniqueNames();
  var folder = '';
  for (final raw in text.split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      folder = '';
      continue;
    }
    if (line.startsWith('SubRep=')) {
      folder = line.substring(7).split(r'\').where((p) => p.trim().isNotEmpty).join('/');
      continue;
    }
    final m = _session.firstMatch(line);
    if (m == null) continue;
    final name = m[1]!.trim();
    final type = m[2];
    final fields = m[3]!.split('%');
    final host = fields.isNotEmpty ? fields[0].trim() : '';
    if ((type != ssh && type != telnet) || host.isEmpty) {
      unusable.add((name: name, issue: ImportIssue.sessionKind));
      continue;
    }
    final user = fields.length > 2 ? fields[2].trim() : '';
    hosts.add(
      ImportedHost(
        alias: names.of(name),
        hostName: host,
        user: user.isEmpty ? null : user,
        port: fields.length > 1 ? int.tryParse(fields[1].trim()) : null,
        group: folder,
        telnet: type == telnet,
      ),
    );
  }
  return ImportFound(hosts: hosts, unusable: unusable);
}
