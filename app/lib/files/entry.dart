import 'dart:io';

import 'package:dartssh2/dartssh2.dart';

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
}

class FileProblemException implements Exception {
  const FileProblemException(this.problem);
  final FileProblem problem;

  @override
  String toString() => 'FileProblemException(${problem.name})';
}

FileProblem problemOf(Object e) => switch (e) {
  FileProblemException(:final problem) => problem,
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
  final int? size;
  final DateTime? modified;
  final int? permissions;
  final String? owner;
  final String? group;
  final int? ownerId;
  final int? groupId;

  bool get isHidden => name.startsWith('.');

  String get extension => extensionOf(name);

  RemoteEntry followed({required bool isDirectory, int? size}) => RemoteEntry(
    name: name,
    path: path,
    isDirectory: isDirectory,
    isLink: true,
    size: size,
    modified: modified,
    permissions: permissions,
    owner: owner,
    group: group,
    ownerId: ownerId,
    groupId: groupId,
  );
}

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
  final out = StringBuffer();
  for (var i = 0; i < 9; i++) {
    out.write(mode & (1 << (8 - i)) != 0 ? letters[i] : '-');
  }
  return out.toString();
}

String joinRemote(String folder, String name) => folder.endsWith('/') ? '$folder$name' : '$folder/$name';

String parentOf(String path) {
  if (path == '/' || !path.contains('/')) return '/';
  final i = path.lastIndexOf('/');
  return i <= 0 ? '/' : path.substring(0, i);
}
