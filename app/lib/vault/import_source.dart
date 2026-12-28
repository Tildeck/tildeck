import 'dart:io';

import '../ssh/known_hosts_file.dart';
import '../ssh/local_files.dart';
import '../ssh/putty_sessions.dart';
import '../ssh/ssh_config.dart';
import '../termius/termius_data.dart';
import 'import_file.dart';
import 'imported_host.dart';

class ImportSource {
  const ImportSource({
    this.files = const DeviceFiles(),
    this.environment,
    this.readPutty = exportPuttySessions,
    this.readTermiusIn = readTermiusFolder,
  });

  final LocalFiles files;
  final Future<List<int>?> Function() readPutty;
  final Future<ImportFound> Function(String folder) readTermiusIn;
  final Map<String, String>? environment;

  bool get computerOffered => !Platform.isAndroid && !Platform.isIOS;

  bool get puttyOffered => Platform.isWindows || readPutty != exportPuttySessions;

  bool get termiusOffered => (Platform.isWindows || readTermiusIn != readTermiusFolder) && termiusFolder(_env) != null;

  Map<String, String> get _env => environment ?? Platform.environment;

  String? get _home => _env['HOME'] ?? _env['USERPROFILE'];

  String? get _sshFolder => _home == null ? null : '$_home${Platform.pathSeparator}.ssh';

  String get _thisUser => _env['USER'] ?? _env['USERNAME'] ?? '';

  Future<ImportFound?> readComputer() async {
    final folder = _sshFolder;
    if (folder == null || !await Directory(folder).exists()) return null;
    final config = await _readText('$folder/config');
    final known = await _readText('$folder/known_hosts');
    final keys = await _keysIn(Directory(folder));
    final defaultKey = _defaultKeys.where((name) => keys.any((key) => key.name == name)).firstOrNull;
    final defaultKeyFile = defaultKey == null ? null : '~/.ssh/$defaultKey';
    final found = config == null
        ? const ImportFound()
        : await readSshConfig(config, included: _included, defaultKeyFile: defaultKeyFile);
    final named = {
      for (final host in found.hosts)
        for (final path in host.identityFiles)
          if (path != defaultKeyFile) _expanded(path).replaceAll(r'\', '/'),
    };
    return ImportFound(
      hosts: found.hosts,
      keys: [
        for (final key in keys)
          if (!named.contains('$folder/${key.name}'.replaceAll(r'\', '/'))) key,
      ],
      knownHosts: known == null ? null : KnownHostsFile.parse(known),
      unusable: found.unusable,
      usualUser: _thisUser,
    );
  }

  static const _defaultKeys = ['id_rsa', 'id_ecdsa', 'id_ed25519'];

  Future<ImportFound?> pickFile() async {
    final picked = await files.pickToUpload();
    return picked.isEmpty ? null : readFile(picked.first);
  }

  Future<ImportFound> readFile(PickedFile file) async {
    final bytes = <int>[];
    await for (final chunk in file.read()) {
      bytes.addAll(chunk);
      if (bytes.length > largestPickedFile) return const ImportFound();
    }
    return readImportFile(file.name, bytes, included: _included);
  }

  Future<ImportFound> readPuttySessions() async {
    final exported = await readPutty();
    return exported == null ? const ImportFound() : parsePuttyRegistry(decodeText(exported), decodeLocal: localText);
  }

  Future<ImportFound> readTermius() async => switch (termiusFolder(_env)) {
    null => const ImportFound(),
    final folder => await readTermiusIn(folder),
  };

  Future<String?> readKeyFile(String path) async => _isNetworkShare(path) ? null : _readText(_expanded(path));

  static bool _isNetworkShare(String path) => RegExp(r'^[/\\]([/\\]|\?\?[/\\])').hasMatch(path);

  String _expanded(String path) {
    final home = _home;
    if (home == null) return path;
    if (path == '~' || path.startsWith('~/') || path.startsWith(r'~\')) return '$home${path.substring(1)}';
    return path.replaceAll('%d', home);
  }

  static const _largestFile = 4 * 1024 * 1024;

  static const largestPickedFile = 32 * 1024 * 1024;

  static Future<String?> _readText(String path) async {
    final file = File(path);
    try {
      if (!await file.exists() || await file.length() > _largestFile) return null;
      return decodeText(await file.readAsBytes());
    } on FileSystemException {
      return null;
    }
  }

  static Future<List<ImportedKey>> _keysIn(Directory folder) async {
    const largestKey = 64 * 1024;
    final keys = <ImportedKey>[];
    try {
      final files = [
        await for (final e in folder.list())
          if (e is File) e,
      ]..sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        if (await file.length() > largestKey) continue;
        final text = await _readText(file.path);
        if (text != null && looksLikePrivateKey(text)) keys.add(ImportedKey(fileNameOf(file.path), text));
      }
    } on FileSystemException {
      return keys;
    }
    return keys;
  }

  Future<List<String>?> _included(String path) async {
    final folder = _sshFolder;
    if (folder == null || _isNetworkShare(path)) return null;
    final expanded = _expanded(path).replaceAll(r'\', '/');
    final absolute = expanded.startsWith('/') || RegExp(r'^[A-Za-z]:/').hasMatch(expanded);
    final full = absolute ? expanded : '${folder.replaceAll(r'\', '/')}/$expanded';
    final files = await _matching(full);
    final wildcard = path.contains(RegExp('[*?]'));
    return files.isEmpty && !wildcard ? null : [for (final file in files) ?await _readText(file)];
  }

  static Future<List<String>> _matching(String path) async {
    final parts = path.split('/');
    var found = [parts.first];
    for (final (i, part) in parts.indexed.skip(1)) {
      final last = i == parts.length - 1;
      if (!part.contains(RegExp('[*?]'))) {
        found = [for (final base in found) '$base/$part'];
        continue;
      }
      final next = <String>[];
      for (final base in found) {
        final folder = Directory('$base/');
        if (!await folder.exists()) continue;
        await for (final entry in folder.list()) {
          if ((last ? entry is File : entry is Directory) && matchesGlob(part, fileNameOf(entry.path))) {
            next.add('$base/${fileNameOf(entry.path)}');
          }
        }
      }
      found = next..sort();
    }
    return [
      for (final file in found)
        if (await File(file).exists()) file,
    ];
  }
}

String fileNameOf(String path) => path.split(RegExp(r'[\\/]')).last;
