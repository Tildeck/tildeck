import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../ssh/known_hosts_file.dart';
import '../ssh/mobaxterm_sessions.dart';
import '../ssh/mtputty_sessions.dart';
import '../ssh/ppk.dart';
import '../ssh/putty_sessions.dart';
import '../ssh/securecrt_sessions.dart';
import '../ssh/ssh_config.dart';
import '../ssh/superputty_sessions.dart';
import '../ssh/winscp_sessions.dart';
import 'ansible_inventory.dart';
import 'host_csv.dart';
import 'imported_host.dart';

String localText(List<int> bytes) {
  if (Platform.isWindows) {
    try {
      return systemEncoding.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }
  return latin1.decode(bytes);
}

String decodeText(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) return _utf16(bytes, Endian.little);
  if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) return _utf16(bytes, Endian.big);
  try {
    return utf8.decode(bytes).replaceFirst('\uFEFF', '');
  } on FormatException {
    return localText(bytes);
  }
}

String _utf16(List<int> bytes, Endian endian) {
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  return String.fromCharCodes([for (var i = 2; i + 1 < data.lengthInBytes; i += 2) data.getUint16(i, endian)]);
}

bool looksLikePrivateKey(String text) => looksLikePpk(text) || text.trimLeft().startsWith(_privateKeyHeader);

final _privateKeyHeader = RegExp(r'-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY-----');

Future<ImportFound> readImportFile(String name, List<int> bytes, {IncludedFiles? included}) async {
  if (_isZip(bytes)) return _mobaXtermBackup(bytes);
  final text = decodeText(bytes);
  if (looksLikePrivateKey(text)) return ImportFound(keys: [ImportedKey(name, text)]);
  if (looksLikePuttyRegistry(text)) return parsePuttyRegistry(text, decodeLocal: localText);
  if (looksLikeSecureCrt(text)) return parseSecureCrt(text);
  if (looksLikeSuperPutty(text)) return parseSuperPutty(text);
  if (looksLikeMtPutty(text)) return parseMtPutty(text);
  if (looksLikeMobaXterm(text)) return parseMobaXterm(text);
  if (looksLikeWinScp(text)) return parseWinScp(text, decodeLocal: localText);
  if (KnownHostsFile.looksLike(text)) return ImportFound(knownHosts: KnownHostsFile.parse(text));
  if (looksLikeHostsCsv(text)) return parseHostsCsv(text);
  if (looksLikeAnsibleInventory(name, text)) return parseAnsibleInventory(text);
  return included == null ? readSshConfig(text) : readSshConfig(text, included: included);
}

bool _isZip(List<int> bytes) =>
    bytes.length > 30 && bytes[0] == 0x50 && bytes[1] == 0x4b && bytes[2] == 0x03 && bytes[3] == 0x04;

ImportFound _mobaXtermBackup(List<int> bytes) {
  const encrypted = 0x01;
  if (bytes[6] & encrypted == 0) return _mobaXtermSessionsIn(bytes) ?? const ImportFound();
  return ImportFound(unlock: (password) => Isolate.run(() => _mobaXtermSessionsIn(bytes, password: password)));
}

ImportFound? _mobaXtermSessionsIn(List<int> bytes, {String? password}) {
  const largestSettings = 16 * 1024 * 1024;
  try {
    for (final file in ZipDecoder().decodeBytes(bytes, password: password)) {
      if (!file.isFile || !file.name.toLowerCase().endsWith('.ini') || file.size > largestSettings) continue;
      final text = decodeText(file.readBytes() ?? const []);
      if (looksLikeMobaXterm(text)) return parseMobaXterm(text);
    }
  } catch (_) {
    return null;
  }
  return null;
}
