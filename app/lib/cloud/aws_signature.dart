import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' show Digest, HMac, KeyParameter, SHA256Digest;

class AwsKey {
  const AwsKey({required this.id, required this.secret, this.sessionToken = ''});

  final String id;
  final String secret;
  final String sessionToken;
}

Map<String, String> signAws({
  required AwsKey key,
  required String region,
  required String service,
  required DateTime at,
  required String method,
  required Uri url,
  Map<String, String> headers = const {},
  String body = '',
}) {
  final time = _amzDate(at.toUtc());
  final day = time.substring(0, 8);
  final signed = {
    for (final MapEntry(key: name, :value) in headers.entries)
      name.toLowerCase(): value.trim().replaceAll(RegExp(' +'), ' '),
    'host': url.host,
    'x-amz-date': time,
    if (key.sessionToken.isNotEmpty) 'x-amz-security-token': key.sessionToken,
  };
  final names = signed.keys.toList()..sort();
  final canonical = [
    method,
    url.path.isEmpty ? '/' : url.path,
    _canonicalQuery(url),
    for (final name in names) '$name:${signed[name]}',
    '',
    names.join(';'),
    _hex(_sha256(utf8.encode(body))),
  ].join('\n');
  final scope = '$day/$region/$service/aws4_request';
  final toSign = ['AWS4-HMAC-SHA256', time, scope, _hex(_sha256(utf8.encode(canonical)))].join('\n');
  var signingKey = hmacSha256(utf8.encode('AWS4${key.secret}'), day);
  for (final part in [region, service, 'aws4_request']) {
    signingKey = hmacSha256(signingKey, part);
  }
  final signature = _hex(hmacSha256(signingKey, toSign));
  return {
    ...signed,
    'authorization':
        'AWS4-HMAC-SHA256 Credential=${key.id}/$scope, SignedHeaders=${names.join(';')}, Signature=$signature',
  };
}

String _canonicalQuery(Uri url) {
  final pairs = [
    for (final MapEntry(:key, value: values) in url.queryParametersAll.entries)
      for (final value in values) '${_encoded(key)}=${_encoded(value)}',
  ]..sort();
  return pairs.join('&');
}

String _encoded(String text) => Uri.encodeComponent(
  text,
).replaceAllMapped(RegExp("[!'()*]"), (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}');

String _amzDate(DateTime at) =>
    '${at.toIso8601String().split('.').first.replaceAll('Z', '').replaceAll(RegExp('[-:]'), '')}Z';

Uint8List _sha256(List<int> bytes) {
  final Digest digest = SHA256Digest();
  return digest.process(Uint8List.fromList(bytes));
}

Uint8List hmacSha256(List<int> key, String text) {
  const blockLength = 64;
  final mac = HMac(SHA256Digest(), blockLength)..init(KeyParameter(Uint8List.fromList(key)));
  return mac.process(utf8.encode(text));
}

String _hex(List<int> bytes) => [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
