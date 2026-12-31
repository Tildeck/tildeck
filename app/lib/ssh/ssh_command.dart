class SshAddress {
  const SshAddress({required this.host, required this.port, required this.username});

  final String host;
  final int port;
  final String username;

  String get _bracketedHost => host.contains(':') ? '[$host]' : host;
}

const _word = r'[A-Za-z0-9._+:][A-Za-z0-9._+:-]*';
final _plain = RegExp('^$_word\$');
final _nameWithDomain = RegExp('^$_word@$_word\$');
final _nameInDomain = RegExp('^$_word\\\\$_word\$');
final _addressWithZone = RegExp('^$_word%[A-Za-z0-9._-]+\$');

String? sshCommand(SshAddress target, {List<SshAddress> jumps = const []}) {
  bool isPlain(String text) => _plain.hasMatch(text);
  bool isPlainName(String name) => name.isEmpty || isPlain(name) || _nameWithDomain.hasMatch(name);
  final isInDomain = _nameInDomain.hasMatch(target.username);
  if (!isInDomain && !isPlainName(target.username)) return null;
  if (!isPlain(target.host) && !_addressWithZone.hasMatch(target.host)) return null;
  if (!jumps.every((jump) => isPlainName(jump.username) && isPlain(jump.host))) return null;
  final address = target.username.isEmpty ? target.host : '${target.username}@${target.host}';
  String hop(SshAddress a) =>
      '${a.username.isEmpty ? '' : '${a.username}@'}${a._bracketedHost}${a.port == 22 ? '' : ':${a.port}'}';
  return [
    'ssh',
    if (target.port != 22) ...['-p', '${target.port}'],
    if (jumps.isNotEmpty) ...['-J', jumps.map(hop).join(',')],
    isInDomain ? '"$address"' : address,
  ].join(' ');
}

String sshLink(SshAddress target) {
  final user = target.username.isEmpty ? '' : '${Uri.encodeComponent(target.username)}@';
  final port = target.port == 22 ? '' : ':${target.port}';
  return 'ssh://$user${target._bracketedHost}$port';
}
