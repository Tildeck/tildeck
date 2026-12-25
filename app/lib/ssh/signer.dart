import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'certificates.dart';
import 'keys.dart' show KeyInfo;
import 'security_key_pair.dart';
import 'ssh_connector.dart' show ConnectProblem;

class SignRequest {
  const SignRequest({required this.server, required this.data, required this.closed, this.forwarded = false});

  final String server;
  final Uint8List data;
  final Future<void> closed;
  final bool forwarded;
}

abstract interface class ExternalSigner {
  String get publicKey;
  String? get certificate;
  Future<Uint8List> sign(SignRequest request);
}

typedef UseSecurityKey = Future<Uint8List> Function(SecurityKeyPair key, SignRequest request);

class SecurityKeySigner implements ExternalSigner {
  SecurityKeySigner(this._key, this._use, {this.certificate})
    : publicKey = KeyInfo.ofBlob(_key.toPublicKey().encode(), '').publicKey;

  final SecurityKeyPair _key;
  final UseSecurityKey _use;

  @override
  final String publicKey;

  @override
  final String? certificate;

  @override
  Future<Uint8List> sign(SignRequest request) => _use(_key, request);
}

class SignerException implements Exception {
  const SignerException(this.problem);
  final ConnectProblem problem;

  @override
  String toString() => 'SignerException($problem)';
}

typedef SignPrompt = Future<Uint8List?> Function(Future<Uint8List> Function() sign);

Future<Uint8List?> signWithoutAsking(Future<Uint8List> Function() sign) => sign();

bool sameSigners(List<ExternalSigner> some, List<ExternalSigner> others) =>
    some.length == others.length &&
    some.indexed.every(((int, ExternalSigner) signer) {
      final other = others[signer.$1];
      return signer.$2.publicKey == other.publicKey && signer.$2.certificate == other.certificate;
    });

typedef LabelledIdentity = ({SSHIdentity identity, String label});

List<LabelledIdentity> signerIdentities(
  ExternalSigner signer,
  Future<Uint8List> Function(ExternalSigner signer, Uint8List data) sign,
) {
  final key = KeyInfo.ofPublicKey(signer.publicKey);
  if (key == null) return const [];
  final certificate = switch (signer.certificate) {
    final text? => readCertificate(text),
    null => null,
  };
  LabelledIdentity identity(String type, Uint8List blob, String name) => (
    identity: SSHIdentity.custom(
      type: _signingAs(type),
      publicKey: SSHRawHostKey(blob),
      signer: (data) async => SSHRawSignature(await sign(signer, data)),
      shouldProbe: true,
    ),
    label: '$type $name',
  );
  return [
    if (certificate != null && certificateMatches(certificate, key.publicKey))
      identity(certificate.type, certificate.blob, certificate.keyId),
    identity(key.type, base64.decode(key.publicKey.split(' ')[1]), key.fingerprint),
  ];
}

String _signingAs(String type) => type.startsWith('ssh-rsa') ? type.replaceFirst('ssh-rsa', 'rsa-sha2-256') : type;
