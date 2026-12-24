class SshAddress {
  const SshAddress({required this.host, required this.port, required this.username});

  final String host;
  final int port;
  final String username;

  String get _bracketedHost => host.contains(':') ? '[$host]' : host;
}

String sshCommand(SshAddress target, {List<SshAddress> jumps = const []}) {
  String hop(SshAddress a) =>
      '${a.username.isEmpty ? '' : '${a.username}@'}${a._bracketedHost}${a.port == 22 ? '' : ':${a.port}'}';
  return [
    'ssh',
    if (target.port != 22) ...['-p', '${target.port}'],
    if (jumps.isNotEmpty) ...['-J', _quoted(jumps.map(hop).join(','))],
    _quoted(target.username.isEmpty ? target.host : '${target.username}@${target.host}'),
  ].join(' ');
}

String sshLink(SshAddress target) {
  final user = target.username.isEmpty ? '' : '${Uri.encodeComponent(target.username)}@';
  final port = target.port == 22 ? '' : ':${target.port}';
  return 'ssh://$user${target._bracketedHost}$port';
}

String _quoted(String word) =>
    RegExp(r'^[A-Za-z0-9_@%+=:,./\[\]-]+$').hasMatch(word) ? word : "'${word.replaceAll("'", r"'\''")}'";
