import 'dart:io';

import 'package:dartssh2/dartssh2.dart';

import '../ssh/ssh_connector.dart' show ConnectException;

enum FileProblem {
  noSftp,
  denied,
  notFound,
  exists,
  failed,
  disconnected,
  tooLarge,
  notText,
  changed,
  localDenied,
  noSpace,
  notEncodable,
  folderAccessLost,
  badName,
  notRegular,
  oldCharacterSet,
  fileInTheWay,
  changedMeanwhile,
}

class FileProblemException implements Exception {
  const FileProblemException(this.problem);
  final FileProblem problem;

  @override
  String toString() => 'FileProblemException(${problem.name})';
}

FileProblem problemOf(Object e) => switch (e) {
  FileProblemException(:final problem) => problem,
  ConnectException() => FileProblem.disconnected,
  SftpStatusError(code: SftpStatusCode.permissionDenied) => FileProblem.denied,
  SftpStatusError(code: SftpStatusCode.noSuchFile) => FileProblem.notFound,
  SftpStatusError(code: SftpStatusCode.noConnection || SftpStatusCode.connectionLost) => FileProblem.disconnected,
  SftpStatusError() => FileProblem.failed,
  SftpAbortError() => FileProblem.disconnected,
  SSHChannelOpenError() => FileProblem.noSftp,
  SftpError() => FileProblem.failed,
  SSHError() => FileProblem.disconnected,
  FileSystemException(:final osError) => _localProblem(osError?.errorCode),
  _ => FileProblem.failed,
};

Object asFileProblem(Object e) =>
    e is FileProblemException || e is ConnectException ? e : FileProblemException(problemOf(e));

const _unreadableCharacter = '\uFFFD';

FileProblem missing(String path) =>
    path.contains(_unreadableCharacter) ? FileProblem.oldCharacterSet : FileProblem.notFound;

FileProblem _localProblem(int? code) => switch ((Platform.isWindows, code)) {
  (true, 2 || 3) || (false, 2) => FileProblem.notFound,
  (true, 112 || 39) || (false, 28) => FileProblem.noSpace,
  _ => FileProblem.localDenied,
};

class RemoteEntry {
  const RemoteEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.isLink,
    this.address,
    this.isSpecial = false,
    this.markedHidden = false,
    this.size,
    this.modified,
    this.permissions,
    this.owner,
    this.group,
    this.ownerId,
    this.groupId,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final bool isLink;
  final String? address;

  final bool isSpecial;
  final bool markedHidden;
  final int? size;
  final DateTime? modified;
  final int? permissions;
  final String? owner;
  final String? group;
  final int? ownerId;
  final int? groupId;

  bool isStill(RemoteEntry? before) =>
      before != null && address == before.address && size == before.size && modified == before.modified;

  bool sharesRightsWith(RemoteEntry? other) =>
      other != null && permissions == other.permissions && ownerId == other.ownerId && groupId == other.groupId;

  bool get isHidden => markedHidden || name.startsWith('.');

  String get extension => extensionOf(name);
}

const _wholeName = '/';

String fileKindOf(String name) => switch (extensionOf(name)) {
  '' => '$_wholeName${name.toLowerCase()}',
  final extension => extension,
};

String fileKindLabel(String kind) => kind.startsWith(_wholeName) ? kind.substring(_wholeName.length) : '.$kind';

String extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
}

String numberedName(String name, int number, {bool isDirectory = false}) {
  final dot = isDirectory ? -1 : name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  return '$stem ($number)$extension';
}

String permissionString(int mode) {
  const letters = 'rwxrwxrwx';
  final out = [for (var i = 0; i < 9; i++) mode & (1 << (8 - i)) != 0 ? letters[i] : '-'];
  for (final (i, letter) in const ['s', 's', 't'].indexed) {
    if (mode & (1 << (11 - i)) == 0) continue;
    final at = i * 3 + 2;
    out[at] = out[at] == 'x' ? letter : letter.toUpperCase();
  }
  return out.join();
}

String joinRemote(String folder, String name) => folder.endsWith('/') ? '$folder$name' : '$folder/$name';

String parentOf(String path) {
  if (path == '/' || !path.contains('/')) return '/';
  final i = path.lastIndexOf('/');
  return i <= 0 ? '/' : path.substring(0, i);
}
