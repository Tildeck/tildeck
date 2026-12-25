import '../vault/imported_host.dart';

final _account = RegExp(r'^(?:\w+:)?([^=:]+@[^=]+)=.+$');

final _session = RegExp(r'^([^=]+)=\s*#\d+#(\d+)%(.*)$');

bool looksLikeMobaXterm(String text) =>
    RegExp(r'^\[Bookmarks(_\d+)?\]\s*$', multiLine: true).hasMatch(text) &&
    text.split(RegExp(r'\r?\n')).any((l) => _session.hasMatch(l.trim()));

ImportFound parseMobaXterm(String text) {
  const ssh = '0';
  const telnet = '1';
  const ownPassword = 'mobauser@mobaserver';
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  final names = UniqueNames();
  final passwords = <String>{};
  var section = '';
  var folder = '';
  for (final raw in text.split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      section = line;
      folder = '';
      continue;
    }
    if (section == '[Passwords]') {
      final account = _account.firstMatch(line)?[1];
      if (account != null && account != ownPassword) passwords.add(account);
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
    String? field(int at) => switch (at < fields.length ? _plain(fields[at].trim()) : '') {
      '' => null,
      final value => value,
    };
    final alias = names.of(name);
    final secure = type == ssh;
    final (jumps, readable) = secure ? _gateways(field(7), field(8), field(9)) : (const <String>[], true);
    if (secure && (!readable || field(19) != null)) unusable.add((name: alias, issue: ImportIssue.proxyKind));
    hosts.add(
      ImportedHost(
        alias: alias,
        hostName: host,
        user: field(2),
        port: int.tryParse(field(1) ?? ''),
        identityFiles: [if (secure) ?_keyPath(field(13))],
        jumps: jumps,
        jumpKeyFile: secure ? _keyPath(field(14)) : null,
        group: folder,
        telnet: type == telnet,
      ),
    );
  }
  unusable.addAll([for (final account in passwords) (name: account, issue: ImportIssue.passwordLeftOut)]);
  return ImportFound(hosts: hosts, unusable: unusable);
}

String _plain(String field) => field
    .replaceAll('__PERCENT__', '%')
    .replaceAll('__DIEZE__', '#')
    .replaceAll('__PTVIRG__', ';')
    .replaceAll('__DBLQUO__', '"')
    .replaceAll('__PIPE__', '|');

String? _keyPath(String? field) {
  const folders = {'_ProfileDir_': '~', '_MyDocuments_': r'~\Documents', '_DesktopDir_': r'~\Desktop'};
  var path = field;
  for (final MapEntry(key: name, value: folder) in folders.entries) {
    path = path?.replaceFirst(name, folder);
  }
  return path;
}

(List<String>, bool) _gateways(String? hosts, String? ports, String? users) {
  if (hosts == null) return (const [], true);
  final names = hosts.split('|');
  final portOf = (ports ?? '').split('|'), userOf = (users ?? '').split('|');
  final hops = <String>[];
  for (final (i, name) in names.indexed) {
    final host = name.trim();
    if (host.isEmpty || host.contains(RegExp(r'[\s@/\\]'))) return (const [], false);
    final user = i < userOf.length ? userOf[i].trim() : '';
    final port = i < portOf.length ? int.tryParse(portOf[i].trim()) : null;
    final address = host.contains(':') ? '[$host]' : host;
    hops.add('${user.isEmpty ? '' : '$user@'}$address${port == null || port == 22 ? '' : ':$port'}');
  }
  return (hops, true);
}
