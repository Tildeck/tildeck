import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../files/entry.dart';
import '../files/file_store.dart';
import '../files/folder_browser.dart';
import '../files/line_ends.dart';
import '../files/opened_copy.dart';
import '../files/sftp_store.dart';
import 'ssh_connector.dart' show ConnectionTarget;

export '../files/entry.dart';
export '../files/folder_browser.dart';

enum TextEncoding { utf8, utf8WithMark, latin1 }

class FileVersion {
  FileVersion(this.path, this.mayReplace);

  FileVersion.of(RemoteEntry entry) : this(entry.path, entry);

  final String path;
  RemoteEntry? mayReplace;
  RemoteEntry? _found;

  bool halfWritten = false;

  String get name => path.substring(path.lastIndexOf('/') + 1);

  void approveFound() => mayReplace = _found;
}

class EditedFile extends FileVersion {
  EditedFile({
    required String path,
    required this.text,
    RemoteEntry? mayReplace,
    required this.lineEnds,
    this.encoding = TextEncoding.utf8,
  }) : super(path, mayReplace);

  String text;
  LineEnds lineEnds;
  TextEncoding encoding;

  String? unsaved;
}

typedef FilesSide = ({FolderBrowser browser, String title});

extension ShownSide on FilesSide {
  String get shownTitle => switch (browser) {
    FileBrowser(:final serverTitle?) => serverTitle,
    _ => title,
  };
}

class FileBrowser extends FolderBrowser {
  FileBrowser(Future<SftpClient> Function() open, {VoidCallback? onClose, bool Function()? autoReconnect})
    : store = SftpStore(open, onClose: onClose, autoReconnect: autoReconnect) {
    store.hold();
    store.onConnection.add(_connectionChanged);
  }

  @override
  final SftpStore store;

  Future<ConnectionTarget?> Function()? terminalTarget;

  String? serverTitle;

  bool dropped = false;

  @override
  bool get loading => super.loading || store.opening;

  final sides = <FilesSide>[];

  bool get isShown => sides.isEmpty || sides.any((side) => side.browser == this);

  Set<FileBrowser> get shownServers {
    final servers = {for (final side in sides) ?_server(side)};
    return servers.isEmpty ? {this} : servers;
  }

  List<String> shownNames(String own) {
    final names = {
      for (final side in sides)
        if (_server(side) case final server?) server == this ? own : side.shownTitle,
    };
    return names.isEmpty ? [own] : names.toList();
  }

  static FileBrowser? _server(FilesSide side) => switch (side.browser) {
    final FileBrowser server => server,
    _ => null,
  };

  final opened = <OpenedCopy>[];

  final editing = <EditedFile>{};

  Iterable<String> get unsaved => [
    for (final file in editing) file.name,
    for (final copy in opened)
      if (copy.unsaved) copy.name,
  ];

  ({int free, int total})? space;

  void disconnect() {
    for (final side in sides) {
      if (side.browser case final FileBrowser server when server != this) server.disconnect();
    }
    if (!store.connected && !store.opening && !store.reconnecting) return;
    store.disconnect();
    dropped = true;
    changed();
  }

  void openedChanged() => changed();

  void clearProblem() {
    problem = null;
    changed();
  }

  void _connectionChanged(FileStore _) {
    if (store.connected) {
      final wasDropped = dropped;
      dropped = false;
      if (wasDropped && !loading) unawaited(_openAgain());
    } else if (store.wasConnected) {
      dropped = true;
      if (!super.loading) connectProblem = store.reconnection.failure;
    }
    changed();
  }

  Future<void> reconnect() {
    store.disconnect();
    store.reconnection.attempt = 0;
    return _openAgain();
  }

  Future<void> _openAgain() async {
    await refresh();
    if (connectProblem == null && problem == FileProblem.notFound && path != null) await start();
  }

  @override
  Future<void> listed() async {
    dropped = false;
    final folder = path!;
    store.space(folder).then((found) {
      if (folder != path || found == space) return;
      space = found;
      changed();
    }).ignore();
  }

  @override
  Future<void> goTo(String typed) {
    final target = typed.trim();
    if (target == '~' || target.startsWith('~/')) {
      return openWhere(() async => _normal('${await store.home()}/${target.substring(1)}'));
    }
    return open(_normal(target.startsWith('/') ? target : joinRemote(path ?? '/', target)));
  }

  static String _normal(String path) {
    final steps = <String>[];
    for (final step in path.split('/')) {
      if (step.isEmpty || step == '.') continue;
      if (step == '..') {
        if (steps.isNotEmpty) steps.removeLast();
      } else {
        steps.add(step);
      }
    }
    return '/${steps.join('/')}';
  }

  Future<void> setPermissions(RemoteEntry entry, int mode) => guard(() async {
    await store.setPermissions(entry.path, mode);
    await refresh();
  });

  static const editLimit = 10 * 1024 * 1024;
  static const previewLimit = 40 * 1024 * 1024;

  Future<Uint8List> _bytes(RemoteEntry entry, int limit) async {
    final now = await store.info(entry.path);
    if (now == null) throw FileProblemException(missing(entry.path));
    if (now.isSpecial) throw const FileProblemException(FileProblem.notRegular);
    if ((now.size ?? 0) > limit) throw const FileProblemException(FileProblem.tooLarge);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in store.read(entry.path)) {
      bytes.add(chunk);
      if (bytes.length > limit) throw const FileProblemException(FileProblem.tooLarge);
    }
    return bytes.takeBytes();
  }

  Future<Uint8List?> preview(RemoteEntry entry) async {
    Uint8List? bytes;
    await guard(() async => bytes = await _bytes(entry, previewLimit));
    return bytes;
  }

  Future<EditedFile?> openText(RemoteEntry entry) async {
    EditedFile? opened;
    await guard(() async {
      final now = await store.info(entry.path);
      final bytes = await _bytes(entry, editLimit);
      final (text, encoding) = decodeText(bytes) ?? (throw const FileProblemException(FileProblem.notText));
      opened = EditedFile(
        path: entry.path,
        text: LineEnds.plain(text),
        mayReplace: now,
        lineEnds: LineEnds.of(text),
        encoding: encoding,
      );
    });
    return opened;
  }

  Future<bool> saveText(EditedFile file, String text) async {
    var saved = false;
    await guard(() async {
      final restored = file.lineEnds.restore(text);
      final bytes = encodeText(restored, file.encoding);
      await replaceContents(file, () => Stream.value(bytes));
      file
        ..text = text
        ..lineEnds = LineEnds.of(restored);
      saved = true;
    });
    return saved;
  }

  Future<void> replaceContents(FileVersion file, Stream<Uint8List> Function() contents) async {
    final now = file._found = await store.info(file.path);
    if (now == null && file.mayReplace != null) throw FileProblemException(missing(file.path));
    if (now != null && !now.isStill(file.mayReplace)) throw const FileProblemException(FileProblem.changed);
    final draft = await store.draft(file.path, replaces: now);
    file.halfWritten = file.halfWritten || draft.inPlace;
    var length = 0;
    try {
      await store.write(draft, contents(), offset: 0, onProgress: (written) => length = written, stop: StopSignal());
      await store.commit(draft, length);
    } catch (e) {
      if (store.connected) await store.discard(draft).catchError((Object _) {});
      if (problemOf(e) == FileProblem.changed) file._found = await store.info(file.path);
      rethrow;
    }
    file.halfWritten = false;
    file.mayReplace = await store.info(file.path);
    store.changed(parentOf(file.path));
  }

  @override
  void dispose() {
    if (disposed) return;
    for (final side in sides) {
      if (side.browser != this) side.browser.dispose();
    }
    for (final copy in opened.toList()) {
      copy.close();
    }
    store.onConnection.remove(_connectionChanged);
    store.release();
    super.dispose();
  }
}

(String, TextEncoding)? decodeText(Uint8List bytes) {
  if (bytes.any((b) => b < 0x20 && !const {0x07, 0x08, 0x09, 0x0a, 0x0c, 0x0d, 0x1b}.contains(b))) return null;
  final marked = bytes.length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf;
  try {
    return (utf8.decode(bytes), marked ? TextEncoding.utf8WithMark : TextEncoding.utf8);
  } on FormatException {
    return (latin1.decode(bytes), TextEncoding.latin1);
  }
}

Uint8List encodeText(String text, TextEncoding encoding) {
  switch (encoding) {
    case TextEncoding.utf8:
      return utf8.encode(text);
    case TextEncoding.utf8WithMark:
      return Uint8List.fromList([0xef, 0xbb, 0xbf, ...utf8.encode(text)]);
    case TextEncoding.latin1:
      if (text.codeUnits.any((c) => c > 0xff)) throw const FileProblemException(FileProblem.notEncodable);
      return latin1.encode(text);
  }
}
