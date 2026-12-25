import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' as pc;

typedef ServerAddress = ({String host, int port});
typedef ServerKey = ({ServerAddress server, String type, String fingerprint});

class _Line {
  _Line(this.names, this.type, this.key);

  final List<String> names;
  final String type;
  final String key;
}

class KnownHostsFile {
  KnownHostsFile._(this._lines, this._revoked);

  factory KnownHostsFile.parse(String text) {
    final lines = <_Line>[];
    final revoked = <String>{};
    for (final raw in const LineSplitter().convert(text)) {
      final words = raw.trim().split(RegExp(r'\s+'));
      final marker = words.first.startsWith('@') ? words.removeAt(0) : null;
      if (words.length < 3 || words.first.startsWith('#') || !_isKeyType(words[1])) continue;
      if (marker == '@revoked') revoked.add(words[2]);
      if (marker == null) lines.add(_Line(words[0].split(','), words[1], words[2]));
    }
    return KnownHostsFile._(lines, revoked);
  }

  static KnownHostsFile? all(List<KnownHostsFile> files) => files.isEmpty
      ? null
      : KnownHostsFile._([for (final file in files) ...file._lines], {for (final file in files) ...file._revoked});

  final List<_Line> _lines;
  final Set<String> _revoked;

  static bool _isKeyType(String word) => RegExp(r'^(ssh-|ecdsa-sha2-|sk-)\S+$').hasMatch(word);

  static bool looksLike(String text) =>
      RegExp(r'^(@\S+\s+)?\S+\s+(ssh-|ecdsa-sha2-|sk-)\S+\s+AAAA', multiLine: true).hasMatch(text);

  static const _preferred = [
    'ssh-ed25519',
    'ssh-rsa',
    'ecdsa-sha2-nistp521',
    'ecdsa-sha2-nistp384',
    'ecdsa-sha2-nistp256',
  ];

  static bool _isHashed(String name) => name.startsWith('|1|');

  static bool _isPattern(String name) => name.contains(RegExp('[*?!]'));

  static ServerAddress _address(String name) {
    final bracketed = RegExp(r'^\[([^\]]+)\]:(\d+)$').firstMatch(name);
    return bracketed == null
        ? (host: name.toLowerCase(), port: 22)
        : (host: bracketed[1]!.toLowerCase(), port: int.parse(bracketed[2]!));
  }

  static String _nameOf(ServerAddress address) =>
      address.port == 22 ? address.host : '[${address.host}]:${address.port}';

  static bool _hashes(String hashed, String name) {
    final parts = hashed.split('|');
    if (parts.length != 4) return false;
    try {
      final hmac = pc.HMac(pc.SHA1Digest(), 64)..init(pc.KeyParameter(base64.decode(parts[2])));
      return base64.encode(hmac.process(utf8.encode(name))) == parts[3];
    } on FormatException {
      return false;
    }
  }

  List<ServerKey> keysFor(Iterable<ServerAddress> servers) {
    final best = <ServerAddress, _Line>{};
    final wanted = {for (final s in servers) (host: s.host.toLowerCase(), port: s.port)};
    for (final line in _lines) {
      final rank = _preferred.indexOf(line.type);
      if (rank < 0 || _revoked.contains(line.key)) continue;
      for (final name in line.names) {
        if (_isPattern(name)) continue;
        final addresses = _isHashed(name) ? wanted.where((s) => _hashes(name, _nameOf(s))) : [_address(name)];
        for (final address in addresses) {
          final current = best[address];
          if (current == null || rank < _preferred.indexOf(current.type)) best[address] = line;
        }
      }
    }
    return [
      for (final MapEntry(key: server, value: line) in best.entries)
        if (_fingerprint(line.key) case final fingerprint?)
          (server: server, type: line.type == 'ssh-rsa' ? 'rsa-sha2-512' : line.type, fingerprint: fingerprint),
    ];
  }

  int unrecognizedFor(Iterable<ServerAddress> servers) {
    final names = [for (final s in servers) _nameOf((host: s.host.toLowerCase(), port: s.port))];
    return {
      for (final line in _lines)
        for (final name in line.names)
          if (_isPattern(name) || (_isHashed(name) && !names.any((known) => _hashes(name, known)))) name,
    }.length;
  }

  static String? _fingerprint(String key) {
    final Uint8List blob;
    try {
      blob = base64.decode(base64.normalize(key));
    } on FormatException {
      return null;
    }
    return 'SHA256:${base64.encode(pc.SHA256Digest().process(blob)).replaceAll('=', '')}';
  }
}
