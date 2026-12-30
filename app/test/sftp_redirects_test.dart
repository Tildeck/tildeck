// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/sftp/sftp_statvfs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/sftp_store.dart';
import 'package:tildeck/ssh/file_browser.dart';

class _File {
  _File(this.text, {this.mode = 0x1a4, this.owner = _me});

  String text;
  int mode;
  int owner;

  (String, int, int) get state => (text, mode, owner);
}

class _Link {
  const _Link(this.target);

  final String target;
}

const _me = 0, _other = 1000;

class _Server implements SftpClient {
  _Server(this.names);

  final Map<String, Object> names;
  final requestsByPath = <String>[];
  final handles = <_Handle>[];
  var mayGiveAway = true;
  String? refusesToOpen;
  var isFull = false;
  void Function(_Server server, String path)? afterOpening;

  static Never _refuse(int code) => throw SftpStatusError(code, 'refused');

  _File _follow(String path) => switch (names[path]) {
    final _File file => file,
    _Link(:final target) => _follow(target),
    _ => _refuse(SftpStatusCode.noSuchFile),
  };

  static SftpFileAttrs attrsOf(Object there) => switch (there) {
    final _File file => SftpFileAttrs(
      size: file.text.length,
      mode: SftpFileMode.value(0x8000 | file.mode),
      userID: file.owner,
      groupID: file.owner,
      modifyTime: 1,
      accessTime: 1,
    ),
    _ => SftpFileAttrs(size: 9, mode: SftpFileMode.value(0xa1ff), userID: _other, groupID: _other),
  };

  void change(_File file, SftpFileAttrs attrs) {
    if (attrs.userID case final owner?) {
      if (!mayGiveAway && owner != file.owner) _refuse(SftpStatusCode.permissionDenied);
      file.owner = owner;
    }
    if (attrs.mode case final mode?) file.mode = mode.value & 0xfff;
    if (attrs.size case final size?) file.text = file.text.padRight(size, '\u0000').substring(0, size);
  }

  @override
  Future<SftpHandsake> get handshake async => SftpHandsake(3, const {'posix-rename@openssh.com': '1'});

  @override
  Future<String> absolute(String path) async => names[path] is _Link ? absolute((names[path]! as _Link).target) : path;

  @override
  Future<SftpFileAttrs> stat(String path, {bool followLink = true}) async =>
      attrsOf(followLink ? _follow(path) : names[path] ?? _refuse(SftpStatusCode.noSuchFile));

  @override
  Future<void> setStat(String path, SftpFileAttrs attrs) async {
    requestsByPath.add('setstat $path');
    change(_follow(path), attrs);
  }

  @override
  Future<SftpFile> open(String filename, {SftpFileOpenMode mode = SftpFileOpenMode.read}) async {
    if (filename == refusesToOpen) _refuse(SftpStatusCode.permissionDenied);
    final creates = mode.flag & SftpFileOpenMode.create.flag != 0;
    if (mode.flag & SftpFileOpenMode.exclusive.flag != 0 && names.containsKey(filename)) {
      _refuse(SftpStatusCode.failure);
    }
    if (creates && isFull) _refuse(SftpStatusCode.failure);
    if (creates && !names.containsKey(filename)) names[filename] = _File('');
    final file = _follow(filename);
    if (mode.flag & SftpFileOpenMode.truncate.flag != 0) file.text = '';
    final handle = _Handle(this, file);
    handles.add(handle);
    afterOpening?.call(this, filename);
    return handle;
  }

  @override
  Future<SftpStatVfs> statvfs(String path) async => SftpStatVfs(
    blockSize: 4096,
    fundamentalBlockSize: 4096,
    totalBlocks: 100,
    freeBlocks: 0,
    freeBlocksForNonRoot: 0,
    totalInodes: 100,
    freeInodes: 50,
    freeInodesForNonRoot: 50,
    fileSystemId: 1,
    isReadOnly: false,
    isNoSuid: false,
    maximumFilenameLength: 255,
  );

  @override
  Future<void> rename(String oldPath, String newPath) async =>
      names[newPath] = names.remove(oldPath) ?? _refuse(SftpStatusCode.noSuchFile);

  @override
  Future<void> remove(String filename) async => names.remove(filename) ?? _refuse(SftpStatusCode.noSuchFile);

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Handle implements SftpFile {
  _Handle(this.server, this.file);

  final _Server server;
  final _File file;
  var closed = false;

  @override
  Future<SftpFileAttrs> stat() async => _Server.attrsOf(file);

  @override
  Future<void> setStat(SftpFileAttrs attrs) async => server.change(file, attrs);

  @override
  Future<void> writeBytes(
    Uint8List data, {
    int offset = 0,
    int chunkSize = 16 * 1024,
    int maxPendingRequests = 64,
  }) async {
    final before = file.text.padRight(offset, '\u0000');
    final end = offset + data.length;
    file.text = before.substring(0, offset) + latin1.decode(data) + (end < before.length ? before.substring(end) : '');
  }

  @override
  Future<void> close() async => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const target = '/srv/app.conf', victim = '/root/secret', setId = 0x9ed, private = 0x180;
  late _Server server;
  late _File secret;
  late SftpStore store;

  void serve(_File file) {
    secret = _File('secret', mode: private);
    server = _Server({target: file, victim: secret});
    store = SftpStore(() async => server, autoReconnect: () => false)..hold();
    addTearDown(store.release);
  }

  void redirect(String path) => server.names[path] = const _Link(victim);

  Future<int> write(Draft draft, String text, {int offset = 0}) async {
    await store.write(draft, Stream.value(latin1.encode(text)), offset: offset, onProgress: (_) {}, stop: StopSignal());
    return offset + text.length;
  }

  Matcher failsWith(FileProblem problem) =>
      throwsA(isA<FileProblemException>().having((e) => e.problem, 'problem', problem));

  void expectSecretIsUntouched() {
    expect(secret.state, ('secret', private, _me));
    expect(server.requestsByPath, isEmpty);
  }

  for (final (which, mode) in [('of a set-id file', setId), ('of an ordinary file', 0x1a4)]) {
    test('a draft $which that is swapped for a link redirects neither rights nor content', () async {
      serve(_File('old', mode: mode, owner: _other));
      final draft = await store.draft(target, replaces: await store.info(target));
      redirect(draft.path);
      final length = await write(draft, 'new');
      await expectLater(store.commit(draft, length), failsWith(FileProblem.failed), reason: 'it was not saved there');
      expectSecretIsUntouched();
    });
  }

  test('nor when the mode of the replaced file changed meanwhile', () async {
    serve(_File('old', owner: _other));
    final draft = await store.draft(target, replaces: await store.info(target));
    final length = await write(draft, 'new');
    redirect(draft.path);
    (server.names[target]! as _File).mode = setId;
    await expectLater(store.commit(draft, length), failsWith(FileProblem.failed));
    expectSecretIsUntouched();
  });

  test('a transfer that fails leaves no file open on the server', () async {
    serve(_File('old'));
    final draft = await store.draft(target, replaces: await store.info(target));
    final failed = store.write(
      draft,
      Stream.error(const FileProblemException(FileProblem.failed)),
      offset: 0,
      onProgress: (_) {},
      stop: StopSignal(),
    );
    await expectLater(failed, failsWith(FileProblem.failed));
    expect(server.handles.every((handle) => handle.closed), isTrue);
  });

  test('a full disk is told when the server cannot even create the file', () async {
    serve(_File('old'));
    server.isFull = true;
    await expectLater(store.draft('/srv/new.txt'), failsWith(FileProblem.noSpace));
  });

  test('a replaced file keeps its owner and its whole mode', () async {
    serve(_File('old', mode: setId, owner: _other));
    final draft = await store.draft(target, replaces: await store.info(target));
    await store.commit(draft, await write(draft, 'new'));
    expect((server.names[target]! as _File).state, ('new', setId, _other));
    expect(server.names.keys, unorderedEquals([target, victim]));
  });

  test('a link that takes the place of the replaced file does not lend its rights', () async {
    serve(_File('secre!', owner: _other));
    final draft = await store.draft(target, replaces: await store.info(target));
    final length = await write(draft, 'new');
    secret.mode = setId;
    redirect(target);
    await expectLater(store.commit(draft, length), failsWith(FileProblem.changed));
    expect((server.names[draft.path]! as _File).state, ('new', 0x1a4, _other));
  });

  group('without a draft, because its owner cannot be kept,', () {
    test('a file is written through one handle', () async {
      serve(_File('older', mode: setId, owner: _other));
      server.mayGiveAway = false;
      final draft = await store.draft(target, replaces: await store.info(target));
      expect(draft.inPlace, isTrue);
      final written = server.names[target]! as _File;
      redirect(target);
      await store.commit(draft, await write(draft, 'new'));
      expect(written.state, ('new', setId, _other));
      expectSecretIsUntouched();
    });

    test('a file written again after a pause is open once', () async {
      serve(_File('older', owner: _other));
      server.mayGiveAway = false;
      final replaces = await store.info(target);
      await store.draft(target, replaces: replaces);
      await store.draft(target, replaces: replaces);
      expect(server.handles.where((handle) => !handle.closed), hasLength(1));
    });

    for (final (what, secretText) in [('another size', 'secret'), ('the same size', 'older')]) {
      test('a file of $what behind a link is not opened in its place', () async {
        serve(_File('older', owner: _other));
        server.mayGiveAway = false;
        secret.text = secretText;
        final replaces = await store.info(target);
        server.afterOpening = (server, path) {
          if (path != target) redirect(target);
        };
        await expectLater(store.draft(target, replaces: replaces), failsWith(FileProblem.changed));
        expect(secret.state, (secretText, private, _me));
      });
    }
  });

  test('a partial file that was deleted during a pause is not left, also while the connection stays', () async {
    serve(_File('old'));
    final draft = await store.draft(target, replaces: await store.info(target));
    await write(draft, 'half');
    server.names.remove(draft.path);
    expect(await store.leftOf(draft), isNull);
    expect(server.handles.every((handle) => handle.closed), isTrue);
  });

  group('after the connection was lost', () {
    late Draft draft;

    setUp(() async {
      serve(_File('old'));
      draft = await store.draft(target, replaces: await store.info(target));
      await write(draft, 'half');
      store.disconnect();
    });

    test('a draft goes on where it was', () async {
      expect((await store.leftOf(draft))!.size, 4);
      await store.commit(draft, await write(draft, ' and rest', offset: 4));
      expect((server.names[target]! as _File).text, 'half and rest');
    });

    test('a draft that became a link or the file of another account is not used again', () async {
      redirect(draft.path);
      expect(await store.leftOf(draft), isNull);
      await expectLater(write(draft, 'x', offset: 4), failsWith(FileProblem.failed));
      server.names[draft.path] = _File('evil', owner: _other);
      expect(await store.leftOf(draft), isNull);
      await expectLater(write(draft, 'x', offset: 4), failsWith(FileProblem.failed));
      expect((server.names[draft.path]! as _File).text, 'evil');
      expectSecretIsUntouched();
    });

    test('a draft that is gone, or may not be opened, is not left', () async {
      server.refusesToOpen = draft.path;
      expect(await store.leftOf(draft), isNull);
      server.refusesToOpen = null;
      server.names.remove(draft.path);
      expect(await store.leftOf(draft), isNull);
    });
  });
}
