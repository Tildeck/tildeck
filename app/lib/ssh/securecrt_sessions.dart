import 'package:xml/xml.dart';

import '../vault/imported_host.dart';

bool looksLikeSecureCrt(String text) => RegExp(r'<VanDyke[\s>]').hasMatch(text);

ImportFound parseSecureCrt(String text) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } on XmlException {
    return const ImportFound();
  }
  final reader = _Reader();
  final root = document.rootElement.childElements.where((e) => _isKey(e) && _name(e) == 'Sessions').firstOrNull;
  if (root != null) reader.read(root, const []);
  return ImportFound(hosts: reader.hosts, unusable: reader.unusable);
}

bool _isKey(XmlElement element) => element.localName == 'key';

String _name(XmlElement element) => element.getAttribute('name') ?? '';

class _Reader {
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  final _names = UniqueNames();

  void read(XmlElement folder, List<String> path) {
    for (final key in folder.childElements.where(_isKey)) {
      final settings = {
        for (final e in key.childElements)
          if (!_isKey(e)) _name(e): e.innerText.trim(),
      };
      final name = _name(key);
      if (!settings.containsKey('Hostname')) {
        read(key, [...path, name]);
      } else if (!(name == 'Default' && path.isEmpty)) {
        _session(name, settings, path.join('/'));
      }
    }
  }

  void _session(String name, Map<String, String> settings, String group) {
    String? text(String setting) => switch (settings[setting] ?? '') {
      '' => null,
      final value => value,
    };
    final protocol = (text('Protocol Name') ?? 'SSH2').toLowerCase();
    final telnet = protocol == 'telnet';
    final host = text('Hostname');
    if (host == null || !(telnet || protocol.startsWith('ssh'))) {
      unusable.add((name: name, issue: ImportIssue.sessionKind));
      return;
    }
    final firewall = text('Firewall Name') ?? 'None';
    final jump = firewall.startsWith('Session:') ? firewall.substring(8).split('/').last : null;
    if (jump == null && firewall != 'None') unusable.add((name: name, issue: ImportIssue.proxyKind));
    final keyFile = (text('Identity Filename V2') ?? text('Identity Filename'))?.replaceFirst(RegExp(r'::\w+$'), '');
    hosts.add(
      ImportedHost(
        alias: _names.of(name),
        hostName: host,
        user: text('Username'),
        port: int.tryParse(text(telnet ? 'Port' : '[SSH2] Port') ?? ''),
        identityFiles: [if (!telnet) ?keyFile],
        jumps: [?jump],
        group: group,
        telnet: telnet,
      ),
    );
  }
}
