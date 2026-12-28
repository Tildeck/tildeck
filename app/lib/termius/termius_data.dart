import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

import '../vault/imported_host.dart';
import 'indexed_db.dart';
import 'termius_import.dart';
import 'windows_credential.dart';

String? termiusFolder(Map<String, String> environment) {
  final roaming = environment['APPDATA'];
  if (roaming == null) return null;
  final folder = '$roaming/Termius/IndexedDB';
  return Directory(folder).existsSync() ? folder : null;
}

Future<ImportFound> readTermiusFolder(String folder) => Isolate.run(() async {
  final written = readWindowsCredential('Termius/localKey');
  if (written == null) throw const FormatException('Termius keeps no key on this computer');
  final key = base64.decode(ascii.decode(written));
  written.fillRange(0, written.length, 0);
  final sodium = await SodiumSumoInit.init();
  final secureKey = SecureKey.fromList(sodium, key);
  key.fillRange(0, key.length, 0);
  try {
    return termiusFound(
      readIndexedDb(folder, mustHave: 'hosts', stores: termiusStores),
      open: (sealed) => openTermiusField(sodium, secureKey, sealed),
    );
  } finally {
    secureKey.dispose();
  }
});

String? openTermiusField(SodiumSumo sodium, SecureKey key, Uint8List sealed) {
  const header = 2;
  final box = sodium.crypto.secretBox;
  final start = header + box.nonceBytes;
  if (sealed.length < start + box.macBytes) return null;
  try {
    final opened = box.openEasy(
      cipherText: Uint8List.sublistView(sealed, start),
      nonce: Uint8List.sublistView(sealed, header, start),
      key: key,
    );
    return utf8.decode(opened);
  } on SodiumException {
    return null;
  } on FormatException {
    return null;
  }
}
