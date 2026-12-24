class QuickTarget {
  const QuickTarget({required this.host, this.port, this.username = '', this.telnet = false, this.isCommand = false});

  final String host;
  final int? port;
  final String username;
  final bool telnet;
  final bool isCommand;

  bool get mayBeSearch => !isCommand && username.isEmpty && port == null;

  int get portOrUsual => port ?? (telnet ? 23 : 22);

  String get label {
    final bracketed = host.contains(':') ? '[$host]' : host;
    final address = port == null || port == (telnet ? 23 : 22) ? bracketed : '$bracketed:$port';
    return username.isEmpty ? address : '$username@$address';
  }

  static final _linkStart = RegExp(r'^(ssh|telnet)://', caseSensitive: false);

  static QuickTarget? ofLink(String text) => _linkStart.hasMatch(text) ? parse(text) : null;

  static QuickTarget? parse(String text) {
    final typed = text.trim();
    final link = _linkStart.firstMatch(typed);
    if (link != null) return _link(typed, telnet: link[1]!.toLowerCase() == 'telnet');
    final words = typed.split(RegExp(r'\s+'));
    return switch (words.first.toLowerCase()) {
      'ssh' when words.length > 1 => _ssh(words.sublist(1)),
      'telnet' when words.length > 1 => _telnet(words.sublist(1)),
      _ when words.length == 1 => _address(typed),
      _ => null,
    };
  }

  static const _harmlessFlags = {'-4', '-6', '-C', '-T', '-q', '-t', '-tt', '-v', '-vv', '-vvv', '-x'};

  static QuickTarget? _ssh(List<String> words) {
    String? destination;
    String? login;
    int? port;
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      if (_harmlessFlags.contains(word)) continue;
      if (word.startsWith('-p') || word.startsWith('-l')) {
        final value = word.length > 2 ? word.substring(2) : (++i < words.length ? words[i] : null);
        if (value == null) return null;
        if (word.startsWith('-l')) {
          login = value;
        } else {
          port = _port(value);
          if (port == null) return null;
        }
      } else if (word.startsWith('-') || destination != null) {
        return null;
      } else {
        destination = word;
      }
    }
    if (destination == null) return null;
    final link = destination.toLowerCase().startsWith('ssh://')
        ? _link(destination, telnet: false)
        : _split(destination, telnet: false, portInAddress: false);
    if (link == null) return null;
    return QuickTarget(host: link.host, port: port ?? link.port, username: login ?? link.username, isCommand: true);
  }

  static QuickTarget? _telnet(List<String> words) {
    if (words.length > 2 || words.first.startsWith('-')) return null;
    final target = _split(words.first, telnet: true, portInAddress: false);
    final port = words.length == 2 ? _port(words[1]) : target?.port;
    if (target == null || (words.length == 2 && port == null)) return null;
    return QuickTarget(host: target.host, port: port, username: target.username, telnet: true, isCommand: true);
  }

  static QuickTarget? _link(String text, {required bool telnet}) {
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return null;
    final String host;
    final String user;
    try {
      host = Uri.decodeComponent(uri.host);
      user = Uri.decodeComponent(uri.userInfo.split(':').first.split(';').first);
    } on ArgumentError {
      return null;
    }
    if (!_isHost(host)) return null;
    return QuickTarget(
      host: host,
      port: uri.hasPort && uri.port > 0 ? uri.port : null,
      username: user,
      telnet: telnet,
      isCommand: true,
    );
  }

  static QuickTarget? _address(String text) {
    final target = _split(text, telnet: false, portInAddress: true);
    if (target == null) return null;
    final plainName = target.username.isEmpty && target.port == null;
    final looksLikeAddress = target.host.contains('.') || target.host.contains(':') || target.host == 'localhost';
    return plainName && !looksLikeAddress ? null : target;
  }

  static QuickTarget? _split(String text, {required bool telnet, required bool portInAddress}) {
    final at = text.lastIndexOf('@');
    final username = at > 0 ? text.substring(0, at) : '';
    var host = text.substring(at + 1);
    int? port;
    final bracketed = RegExp(r'^\[([^\]]+)\](?::(\d+))?$').firstMatch(host);
    if (bracketed != null) {
      host = bracketed[1]!;
      if (bracketed[2] != null) {
        port = _port(bracketed[2]!);
        if (port == null) return null;
      }
    } else if (portInAddress && ':'.allMatches(host).length == 1) {
      final colon = host.indexOf(':');
      port = _port(host.substring(colon + 1));
      if (port == null) return null;
      host = host.substring(0, colon);
    }
    if (at == 0 || !_isHost(host)) return null;
    return QuickTarget(host: host, port: port, username: username, telnet: telnet);
  }

  static bool _isHost(String host) => host.contains(':')
      ? RegExp(r'^[0-9a-fA-F:.]+(%[A-Za-z0-9_.-]+)?$').hasMatch(host)
      : RegExp(r'^[\p{L}\p{N}_]([\p{L}\p{N}_.-]*[\p{L}\p{N}_.])?$', unicode: true).hasMatch(host) &&
            !host.contains('..');

  static int? _port(String text) {
    final port = int.tryParse(text);
    return port == null || port < 1 || port > 65535 ? null : port;
  }
}
