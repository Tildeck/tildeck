import 'package:xml/xml.dart';

import '../vault/imported_host.dart';

bool looksLikeMtPutty(String text) => RegExp(r'<Servers[\s>]').hasMatch(text) && RegExp(r'<Putty[\s>/]').hasMatch(text);

ImportFound parseMtPutty(String text) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } on XmlException {
    return const ImportFound();
  }
  final root = document.rootElement;
  final servers = root.localName == 'Servers' ? root : root.getElement('Servers');
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  final names = UniqueNames();

  void read(XmlElement parent, List<String> group) {
    for (final node in parent.findElements('Node')) {
      if (node.getAttribute('Type') != '1') {
        final folder = _text(node, 'DisplayName')?.replaceAll('/', '-');
        read(node, [...group, ?folder]);
        continue;
      }
      final session = _text(node, 'SavedSession');
      final host = _text(node, 'ServerName');
      final arguments = _text(node, 'CLParams') ?? '';
      final kind = switch (_text(node, 'PuttyConType')) {
        null || '0' => RegExp(r'(^|\s)-telnet(\s|$)').hasMatch(arguments) ? _telnet : _ssh,
        final chosen => chosen,
      };
      final name = _text(node, 'DisplayName') ?? host ?? session ?? '';
      if (kind != _ssh && kind != _telnet) {
        unusable.add((name: name, issue: ImportIssue.sessionKind));
        continue;
      }
      if (host == null) {
        unusable.add((name: name, issue: ImportIssue.inPuttySession));
        continue;
      }
      final alias = names.of(name);
      if (_text(node, 'Password') != null || RegExp(r'(^|\s)-pw(file)?\s').hasMatch(arguments)) {
        unusable.add((name: alias, issue: ImportIssue.passwordLeftOut));
      }
      final telnet = kind == _telnet;
      hosts.add(
        ImportedHost(
          alias: alias,
          hostName: host,
          user: _text(node, 'UserName') ?? _argument(arguments, 'l'),
          port: _portIn(_text(node, 'Port')) ?? _portIn(_argument(arguments, 'P')),
          identityFiles: [if (!telnet) ?_argument(arguments, 'i')],
          group: group.join('/'),
          telnet: telnet,
        ),
      );
    }
  }

  for (final container in servers?.childElements ?? const <XmlElement>[]) {
    read(container, const []);
  }
  return ImportFound(hosts: hosts, unusable: unusable);
}

const _telnet = '2';
const _ssh = '4';

String? _text(XmlElement node, String name) => switch (node.getElement(name)?.innerText.trim() ?? '') {
  '' => null,
  final value => value,
};

int? _portIn(String? text) => switch (int.tryParse(text ?? '')) {
  null || 0 => null,
  final port => port,
};

String? _argument(String arguments, String flag) {
  final found = RegExp('(?:^|\\s)-$flag\\s+(?:"([^"]+)"|(\\S+))').firstMatch(arguments);
  return found?[1] ?? found?[2];
}
