import 'package:xml/xml.dart';

import '../vault/imported_host.dart';

bool looksLikeSuperPutty(String text) => RegExp(r'<ArrayOfSessionData[\s>/]').hasMatch(text);

ImportFound parseSuperPutty(String text) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(text);
  } on XmlException {
    return const ImportFound();
  }
  final hosts = <ImportedHost>[];
  final unusable = <Unusable>[];
  final names = UniqueNames();
  for (final session in document.rootElement.childElements.where((e) => e.localName == 'SessionData')) {
    String? text(String name) => switch (session.getAttribute(name)?.trim() ?? '') {
      '' => null,
      final value => value,
    };
    final path = (text('SessionId') ?? '').split('/').where((part) => part.isNotEmpty).toList();
    final name = text('SessionName') ?? path.lastOrNull ?? '';
    final protocol = (text('Proto') ?? 'SSH').toLowerCase();
    final telnet = protocol == 'telnet';
    final host = text('Host');
    if (host == null || !(telnet || protocol.startsWith('ssh'))) {
      unusable.add((name: name, issue: ImportIssue.sessionKind));
      continue;
    }
    final alias = names.of(name.isEmpty ? host : name);
    final arguments = text('ExtraArgs') ?? '';
    if (RegExp(r'(^|\s)-pw(file)?\s').hasMatch(arguments)) {
      unusable.add((name: alias, issue: ImportIssue.passwordLeftOut));
    }
    final keyFile = RegExp(r'(?:^|\s)-i\s+(?:"([^"]+)"|(\S+))').firstMatch(arguments);
    hosts.add(
      ImportedHost(
        alias: alias,
        hostName: host,
        user: text('Username'),
        port: int.tryParse(text('Port') ?? ''),
        identityFiles: [if (!telnet) ?(keyFile?[1] ?? keyFile?[2])],
        group: path.isEmpty ? '' : path.sublist(0, path.length - 1).join('/'),
        telnet: telnet,
      ),
    );
  }
  return ImportFound(hosts: hosts, unusable: unusable);
}
