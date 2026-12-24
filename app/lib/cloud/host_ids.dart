import 'dart:convert';

import 'aws_signature.dart';

String hostIdFor(String seed, String machine) {
  final b = hmacSha256(utf8.encode(seed), machine).sublist(0, 16);
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final hex = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
  const parts = [0, 8, 12, 16, 20, 32];
  return [for (var i = 1; i < parts.length; i++) hex.substring(parts[i - 1], parts[i])].join('-');
}
