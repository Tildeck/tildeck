import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'log_note.dart';

const _unreadableLogNote = (bookmarked: true, comment: '');

Future<Directory> plainLogsDirectory() async {
  final separator = Platform.pathSeparator;
  if (Platform.isAndroid) {
    final leftOutOfPhoneBackups = '${(await getApplicationSupportDirectory()).parent.path}${separator}no_backup';
    return Directory('$leftOutOfPhoneBackups${separator}logs');
  }
  final documents = await getApplicationDocumentsDirectory();
  if (!await documents.exists()) throw PathNotFoundException(documents.path, const OSError());
  return Directory('${documents.path}${separator}Tildeck${separator}logs');
}

class PlainLog {
  const PlainLog({required this.file, required this.address, required this.startedAt, required this.writtenAt});

  static final _name = RegExp(r'^(\d{4})-(\d\d)-(\d\d) (\d\d)-(\d\d)-(\d\d) ([A-Za-z0-9._@-]*)(?: \(\d+\))?\.log$');

  static Future<List<PlainLog>> allIn(Directory folder) async {
    if (!await folder.exists()) return const [];
    return [
      await for (final entry in folder.list(followLinks: false))
        if (entry is File) ?await _of(entry),
    ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  }

  static Future<PlainLog?> _of(File file) async {
    final parts = _name.firstMatch(_nameOf(file));
    if (parts == null) return null;
    int part(int i) => int.parse(parts.group(i)!);
    return PlainLog(
      file: file,
      address: parts.group(7)!,
      startedAt: DateTime(part(1), part(2), part(3), part(4), part(5), part(6)),
      writtenAt: await file.lastModified(),
    );
  }

  static String _nameOf(File file) => file.path.substring(file.path.lastIndexOf(Platform.pathSeparator) + 1);

  static const _besideLogs = ['connections', 'notes'];

  static Future<List<File>> leftoversIn(Directory folder) async => [
    for (final name in _besideLogs)
      if (Directory([folder.path, name].join(Platform.pathSeparator)) case final beside when await beside.exists())
        await for (final entry in beside.list(followLinks: false))
          if (entry is File && _name.hasMatch(_nameOf(entry)))
            if (!await File([folder.path, _nameOf(entry)].join(Platform.pathSeparator)).exists()) entry,
  ];

  static File _beside(File log, String folder) =>
      File([log.parent.path, folder, _nameOf(log)].join(Platform.pathSeparator));

  static Future<String> _textBeside(File log, String folder) async =>
      utf8.decode(await _beside(log, folder).readAsBytes(), allowMalformed: true);

  Future<List<String>?> connections() async {
    try {
      return const LineSplitter().convert(await _textBeside(file, 'connections'));
    } on PathNotFoundException {
      return null;
    }
  }

  Future<LogNote> note() async {
    try {
      final saved = jsonDecode(await _textBeside(file, 'notes'));
      if (saved is! Map) return _unreadableLogNote;
      final comment = saved['comment'];
      return (bookmarked: saved['bookmarked'] != false, comment: comment is String ? comment : '');
    } on PathNotFoundException {
      return noLogNote;
    } on FormatException {
      return _unreadableLogNote;
    }
  }

  final File file;
  final String address;
  final DateTime startedAt;
  final DateTime writtenAt;

  static const _clockSlack = Duration(seconds: 2);

  bool covers(DateTime at) => !at.isBefore(startedAt) && !at.isAfter(writtenAt.add(_clockSlack));

  Future<void> delete() async {
    await file.delete().onError<PathNotFoundException>((_, _) => file);
    for (final folder in _besideLogs) {
      await _beside(file, folder).delete().then((_) {}, onError: (_) {});
    }
  }
}

class PlainLogOwners {
  PlainLogOwners(this._vault) {
    void known(HostEntry host, String label) => _hosts.putIfAbsent(_addressInName(label), () => (host, label));
    for (final host in _vault.hosts) {
      known(host, withInheritedAddress(_vault, host).label);
      if (host.telnet != null) known(host, withInheritedAddress(_vault, host.overTelnet).label);
    }
    for (final connection in _vault.history) {
      final host = _vault.entry<HostEntry>(connection.hostId);
      if (host != null) known(host, connection.label);
      (_connections[_addressInName(connection.label)] ??= []).add(connection);
    }
  }

  static String _addressInName(String label) => label.replaceAll(RegExp(r'[^A-Za-z0-9._@-]+'), '_');

  final PersonalVault _vault;
  final _hosts = <String, (HostEntry, String)>{};
  final _connections = <String, List<ConnectionLogEntry>>{};

  String addressOf(PlainLog log) => _connections[log.address]?.first.label ?? _hosts[log.address]?.$2 ?? log.address;

  String? hostOf(PlainLog log, List<String>? saved) {
    final during = (_connections[log.address] ?? const []).where(
      (connection) => saved?.contains(connection.id) ?? log.covers(connection.startedAt),
    );
    return during.map((connection) => _vault.entry<HostEntry>(connection.hostId)?.id).nonNulls.firstOrNull ??
        _hosts[log.address]?.$1.id;
  }

  List<String> connectionsDuring(PlainLog log) => [
    for (final connection in _connections[log.address] ?? const <ConnectionLogEntry>[])
      if (log.covers(connection.startedAt) && !_wasElsewhere(connection) && !_neverOpened(connection)) connection.id,
  ];

  bool _wasElsewhere(ConnectionLogEntry connection) {
    final here = _vault.account?.deviceName;
    return connection.device != null && here != null && connection.device != here;
  }

  static bool _neverOpened(ConnectionLogEntry connection) =>
      connection.failed &&
      (connection.endedAt?.difference(connection.startedAt) ?? Duration.zero) < const Duration(milliseconds: 100);
}
