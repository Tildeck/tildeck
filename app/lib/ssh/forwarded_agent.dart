import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/ssh_message.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'security_key_pair.dart';

class ForwardedAgent implements SSHAgentHandler {
  ForwardedAgent(List<OpenSSHKeyPair> keys, this._sign)
    : _inMemory = SSHKeyPairAgent(keys),
      _onSecurityKeys = [
        for (final key in keys)
          if (key is SecurityKeyPair) (key: key, blob: key.toPublicKey().encode()),
      ];

  final SSHAgentHandler _inMemory;
  final List<({SecurityKeyPair key, Uint8List blob})> _onSecurityKeys;
  final Future<Uint8List> Function(SecurityKeyPair key, Uint8List data) _sign;

  @override
  Future<Uint8List> handleRequest(Uint8List request) async {
    final reader = SSHMessageReader(request);
    if (request.isEmpty || reader.readUint8() != SSHAgentProtocol.signRequest) return _inMemory.handleRequest(request);
    final blob = reader.readString();
    final held = _onSecurityKeys.where((held) => listEquals(held.blob, blob)).firstOrNull;
    if (held == null) return _inMemory.handleRequest(request);
    final signature = await _sign(held.key, reader.readString());
    return (SSHMessageWriter()
          ..writeUint8(SSHAgentProtocol.signResponse)
          ..writeString(signature))
        .takeBytes();
  }
}
