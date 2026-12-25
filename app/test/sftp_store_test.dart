import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/sftp_store.dart';
import 'package:tildeck/ssh/file_browser.dart';

class ServerThatNeverReplaces implements SftpClient {
  ServerThatNeverReplaces(this.files);

  final Map<String, String> files;
  final refusesToRename = <String>{};
  final modes = <String, int>{};

  static Never _refuse(int code) => throw SftpStatusError(code, 'refused');

  @override
  Future<SftpHandsake> get handshake async => SftpHandsake(3, const {});

  @override
  Future<void> rename(String oldPath, String newPath) async {
    if (!files.containsKey(oldPath)) _refuse(SftpStatusCode.noSuchFile);
    if (refusesToRename.contains(oldPath) || files.containsKey(newPath)) _refuse(SftpStatusCode.failure);
    files[newPath] = files.remove(oldPath)!;
  }

  @override
  Future<SftpFileAttrs> stat(String path, {bool followLink = true}) async =>
      SftpFileAttrs(size: files[path]?.length ?? _refuse(SftpStatusCode.noSuchFile));

  @override
  Future<void> setStat(String path, SftpFileAttrs attrs) async => modes[path] = attrs.mode!.value;

  @override
  Future<void> remove(String filename) async {
    if (files.remove(filename) == null) _refuse(SftpStatusCode.noSuchFile);
  }

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const approved = RemoteEntry(name: 'app.conf', path: '/etc/app.conf', isDirectory: false, isLink: false, size: 3);
  const draft = Draft('/etc/.tildeck-0123456789ab.part', '/etc/app.conf', replaces: approved);

  SftpStore storeOn(ServerThatNeverReplaces server) {
    final store = SftpStore(() async => server)..hold();
    addTearDown(store.release);
    return store;
  }

  test('on a server that cannot replace in one step, a rename that fails leaves the original in place', () async {
    final server = ServerThatNeverReplaces({'/etc/app.conf': 'old', draft.path: 'new'})
      ..refusesToRename.add(draft.path);
    final store = storeOn(server);
    await expectLater(
      store.commit(draft, 3),
      throwsA(isA<FileProblemException>().having((e) => e.problem, 'problem', FileProblem.failed)),
    );
    expect(server.files, {'/etc/app.conf': 'old', draft.path: 'new'});
    await store.discard(draft);
    expect(server.files, {'/etc/app.conf': 'old'});
  });

  test('there a file is replaced, and nothing is left beside it', () async {
    final server = ServerThatNeverReplaces({'/etc/app.conf': 'old', draft.path: 'new'});
    await storeOn(server).commit(draft, 3);
    expect(server.files, {'/etc/app.conf': 'new'});
  });

  test('there a file that is gone meanwhile is written again', () async {
    final server = ServerThatNeverReplaces({draft.path: 'new'});
    await storeOn(server).commit(draft, 3);
    expect(server.files, {'/etc/app.conf': 'new'});
  });

  test(
    'a partial file can still be written when the user is asked again before it replaces a read-only file',
    () async {
      const readOnly = 0x124;
      final server = ServerThatNeverReplaces({'/etc/app.conf': 'newer', draft.path: 'new'});
      final store = storeOn(server);
      final ofReadOnly = Draft(draft.path, draft.target, permissions: readOnly, replaces: approved);
      await expectLater(store.commit(ofReadOnly, 3), throwsA(isA<FileProblemException>()));
      expect(server.modes, isEmpty);
      await store.commit(ofReadOnly.goingTo(draft.target, replaces: await store.info(draft.target)), 3);
      expect(
        [server.files, server.modes],
        [
          {'/etc/app.conf': 'new'},
          {draft.path: readOnly},
        ],
      );
    },
  );

  test('a file that is not the one that was to be replaced stays, on a server and on this computer', () async {
    final server = ServerThatNeverReplaces({'/etc/app.conf': 'newer', draft.path: 'new'});
    final changed = throwsA(isA<FileProblemException>().having((e) => e.problem, 'problem', FileProblem.changed));
    await expectLater(storeOn(server).commit(draft, 3), changed);
    expect(server.files, {'/etc/app.conf': 'newer', draft.path: 'new'});

    final folder = await Directory.systemTemp.createTemp('tildeck-replace');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/app.conf')..writeAsStringSync('old');
    final store = LocalStore.instance;
    final local = await store.draft(file.path, replaces: await store.info(file.path));
    await File(local.path).writeAsString('new');
    file.writeAsStringSync('newer');
    await expectLater(store.commit(local, 3), changed);
    expect(file.readAsStringSync(), 'newer');
    await store.commit(local.goingTo(file.path, replaces: await store.info(file.path)), 3);
    expect(file.readAsStringSync(), 'new');
  });
}
