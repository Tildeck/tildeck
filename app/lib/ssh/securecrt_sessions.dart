import 'package:xml/xml.dart';

import '../vault/imported_host.dart';
import '../vault/models.dart' show ForwardKind;

bool looksLikeSecureCrt(String text) => RegExp(r'<VanDyke[\s>]').hasMatch(text);

ImportFound parseSecureCrt(String text) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } on XmlException {
    return const ImportFound();
  }
  final reader = _Reader();
  final keys = document.rootElement.childElements.where(_isKey);
  final root = keys.where((e) => _name(e) == 'Sessions').firstOrNull;
  if (root != null) reader.read(root, const []);
  final hosts = reader.hosts();
  for (final bar in keys.where((e) => _name(e).startsWith('ButtonBar')).expand((e) => e.childElements)) {
    final buttons = _lines(bar).length;
    if (buttons > 0) reader.unusable.add((name: '${_name(bar)} ($buttons)', issue: ImportIssue.buttons));
  }
  return ImportFound(hosts: hosts, unusable: reader.unusable);
}

bool _isKey(XmlElement element) => element.localName == 'key';

String _name(XmlElement element) => element.getAttribute('name') ?? '';

List<String> _lines(XmlElement array) => [
  for (final line in array.childElements)
    if (line.innerText.trim().isNotEmpty) line.innerText.trim(),
];

class _Session {
  _Session(this.path, XmlElement key)
    : _settings = {
        for (final e in key.childElements)
          if (!_isKey(e)) _name(e): e,
      };

  final List<String> path;
  final Map<String, XmlElement> _settings;

  String? text(String setting) => switch (_settings[setting]?.innerText.trim() ?? '') {
    '' => null,
    final value => value,
  };

  List<String> lines(String setting) => switch (_settings[setting]) {
    null => const [],
    final array => _lines(array),
  };

  late final protocol = (text('Protocol Name') ?? 'SSH2').toLowerCase();
  late final telnet = protocol == 'telnet';
  late final usable = text('Hostname') != null && (telnet || protocol.startsWith('ssh'));
}

class _Reader {
  final unusable = <Unusable>[];
  final _sessions = <_Session>[];

  void read(XmlElement folder, List<String> path) {
    for (final key in folder.childElements.where(_isKey)) {
      final name = _name(key);
      if (!key.childElements.any((e) => _name(e) == 'Hostname')) {
        read(key, [...path, name]);
      } else if (!(name == 'Default' && path.isEmpty)) {
        _sessions.add(_Session([...path, name], key));
      }
    }
  }

  List<ImportedHost> hosts() {
    final names = UniqueNames();
    final aliases = {
      for (final session in _sessions)
        if (session.usable) session: names.of(session.path.last),
    };
    final byPath = {for (final MapEntry(:key, :value) in aliases.entries) key.path.join('/').toLowerCase(): value};
    unusable.addAll([
      for (final session in _sessions)
        if (!session.usable) (name: session.path.last, issue: ImportIssue.sessionKind),
    ]);
    return [for (final MapEntry(:key, :value) in aliases.entries) _host(key, value, byPath)];
  }

  ImportedHost _host(_Session session, String alias, Map<String, String> aliasByPath) {
    final telnet = session.telnet;
    final firewall = session.text('Firewall Name') ?? 'None';
    final jump = firewall.startsWith('Session:')
        ? aliasByPath[firewall.substring(8).replaceAll(r'\', '/').toLowerCase()]
        : null;
    if (jump == null && firewall != 'None') unusable.add((name: alias, issue: ImportIssue.proxyKind));
    if ((session.text('Password V2') ?? session.text('Password')) != null) {
      unusable.add((name: alias, issue: ImportIssue.passwordLeftOut));
    }
    final keyFile = (session.text('Identity Filename V2') ?? session.text('Identity Filename'))?.replaceFirst(
      RegExp(r'::\w+$'),
      '',
    );
    return ImportedHost(
      alias: alias,
      hostName: session.text('Hostname'),
      user: session.text('Username'),
      port: int.tryParse(session.text(telnet ? 'Port' : '[SSH2] Port') ?? ''),
      identityFiles: [if (!telnet) ?keyFile],
      jumps: [?jump],
      forwards: [
        if (!telnet)
          for (final (table, kind) in const [('Port', ForwardKind.local), ('Reverse', ForwardKind.remote)])
            for (final version in const [2, 3])
              for (final rule in session.lines('$table Forward Table V$version'))
                ?_forward(alias, kind, version == 3 ? rule.substring(rule.indexOf('|') + 1) : rule),
      ],
      group: session.path.sublist(0, session.path.length - 1).join('/'),
      telnet: telnet,
    );
  }

  ImportedForward? _forward(String alias, ForwardKind kind, String rule) {
    final fields = [for (final field in rule.split('|')) field.trim()];
    String at(int i) => i < fields.length ? fields[i] : '';
    final comma = at(1).lastIndexOf(',');
    final listen = comma < 0 ? at(1) : '[${at(1).substring(0, comma).trim()}]:${at(1).substring(comma + 1).trim()}';
    final elsewhere = at(2) == '1';
    final forward = parseTunnel(
      at(3).startsWith('socks') && !elsewhere ? ForwardKind.dynamic : kind,
      listen,
      '[${elsewhere ? at(3) : 'localhost'}]:${at(4)}',
    );
    if (forward == null) unusable.add((name: '$alias: ${at(0)}', issue: ImportIssue.tunnel));
    return forward;
  }
}
