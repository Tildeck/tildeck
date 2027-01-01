import 'host_settings.dart';
import 'imported_host.dart';
import 'vault.dart';

const _columns = ['name', 'host', 'port', 'username', 'group', 'tags', 'protocol'];

const _aliases = {
  'name': 'name',
  'label': 'name',
  'alias': 'name',
  'title': 'name',
  'host': 'host',
  'hostname': 'host',
  'hostname/ip': 'host',
  'address': 'host',
  'ip': 'host',
  'ip address': 'host',
  'server': 'host',
  'port': 'port',
  'username': 'username',
  'user': 'username',
  'login': 'username',
  'password': 'password',
  'group': 'group',
  'groups': 'group',
  'folder': 'group',
  'tags': 'tags',
  'tag': 'tags',
  'protocol': 'protocol',
};

const hostsCsvTemplate =
    'name,host,port,username,password,group,tags,protocol\r\n'
    'Web server,web.example.com,22,deploy,,Production/Web,nginx;eu-west,ssh\r\n'
    'Core switch,10.0.0.2,23,admin,,Network,,telnet\r\n';

List<List<String>> parseCsv(String text, {String separator = ','}) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  var i = 0;
  void endField() {
    row.add(field.toString());
    field.clear();
  }

  void endRow() {
    endField();
    if (row.any((f) => f.trim().isNotEmpty)) rows.add(row);
    row = <String>[];
  }

  while (i < text.length) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        field.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == separator) {
      endField();
    } else if (ch == '\n') {
      endRow();
    } else if (ch != '\r') {
      field.write(ch);
    }
    i++;
  }
  if (field.isNotEmpty || row.isNotEmpty) endRow();
  return rows;
}

List<String?> _columnsIn(List<String> header) => [for (final h in header) _aliases[h.trim().toLowerCase()]];

String _withoutSeparatorHint(String text) => text.replaceFirst(RegExp(r'^sep=.\r?\n', caseSensitive: false), '');

String? _separatorOf(String text) {
  final header = _withoutSeparatorHint(text).split('\n').first;
  for (final separator in [',', ';', '\t']) {
    final names = parseCsv(header, separator: separator).firstOrNull ?? const [];
    if (names.length > 1 && _columnsIn(names).contains('host')) return separator;
  }
  return null;
}

bool looksLikeHostsCsv(String text) => _separatorOf(text) != null;

ImportFound parseHostsCsv(String text) {
  final separator = _separatorOf(text);
  if (separator == null) return const ImportFound();
  final rows = parseCsv(_withoutSeparatorHint(text), separator: separator);
  final columns = _columnsIn(rows.first);
  final names = UniqueNames();
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  for (final (number, row) in rows.indexed.skip(1)) {
    String? get(String column) {
      final i = columns.indexOf(column);
      return i < 0 || i >= row.length || row[i].trim().isEmpty ? null : row[i].trim();
    }

    final host = get('host');
    final protocol = get('protocol')?.toLowerCase() ?? 'ssh';
    final telnet = protocol == 'telnet';
    if (host == null || !(telnet || protocol.startsWith('ssh'))) {
      unusable.add((name: get('name') ?? host ?? '#${number + 1}', issue: ImportIssue.sessionKind));
      continue;
    }
    final passwordColumn = columns.indexOf('password');
    final password = passwordColumn < 0 || passwordColumn >= row.length ? '' : row[passwordColumn];
    hosts.add(
      ImportedHost(
        alias: names.of(get('name') ?? host),
        hostName: host,
        user: get('username'),
        port: int.tryParse(get('port') ?? ''),
        password: password.isEmpty ? null : password,
        group: get('group') ?? '',
        tags: [
          for (final tag in (get('tags') ?? '').split(RegExp('[;,|]')))
            if (tag.trim().isNotEmpty) tag.trim(),
        ],
        telnet: telnet,
      ),
    );
  }
  return ImportFound(hosts: hosts, unusable: unusable);
}

String _field(String value) => value.contains(RegExp(r'[",\n\r]')) ? '"${value.replaceAll('"', '""')}"' : value;

String hostsToCsv(Vault vault) {
  final lines = [
    _columns.join(','),
    for (final h in vault.hosts.map((host) => withAddressInTheVault(vault, host)))
      [h.name, h.host, '${h.port}', h.username, h.group, h.tags.join(';'), h.protocol.name].map(_field).join(','),
  ];
  return '${lines.join('\r\n')}\r\n';
}
