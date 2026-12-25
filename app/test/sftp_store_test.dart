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

typedef Rights = ({int mode, int user, int group});

class ServerWithOwners extends ServerThatNeverReplaces {
  ServerWithOwners(super.files, this.rights, {this.mayGiveAway = true});

  final Map<String, Rights> rights;
  final bool mayGiveAway;

  @override
  Future<SftpFileAttrs> stat(String path, {bool followLink = true}) async {
    final size = (await super.stat(path)).size;
    final (:mode, :user, :group) = rights[path]!;
    return SftpFileAttrs(size: size, mode: SftpFileMode.value(mode), userID: user, groupID: group);
  }

  @override
  Future<void> setStat(String path, SftpFileAttrs attrs) async {
    final now = rights[path]!;
    final user = attrs.userID ?? now.user, group = attrs.groupID ?? now.group;
    if (!mayGiveAway && user != now.user) ServerThatNeverReplaces._refuse(SftpStatusCode.permissionDenied);
    rights[path] = (mode: attrs.mode?.value ?? now.mode, user: user, group: group);
  }

  @override
  Future<void> rename(String oldPath, String newPath) async {
    await super.rename(oldPath, newPath);
    rights[newPath] = rights.remove(oldPath)!;
  }

  @override
  Future<void> remove(String filename) async {
    await super.remove(filename);
    rights.remove(filename);
  }

  @override
  Future<SftpFile> open(String filename, {SftpFileOpenMode mode = SftpFileOpenMode.read}) async {
    files.putIfAbsent(filename, () => '');
    rights.putIfAbsent(filename, () => (mode: 0x1a4, user: 1, group: 1));
    return _OpenFile(this, filename);
  }
}

class _OpenFile implements SftpFile {
  _OpenFile(this.server, this.path);

  final ServerWithOwners server;
  final String path;

  @override
  Future<SftpFileAttrs> stat() => server.stat(path);

  @override
  Future<void> setStat(SftpFileAttrs attrs) => server.setStat(path, attrs);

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

  for (final mayGiveAway in [true, false]) {
    test(
      'a file approved last ${mayGiveAway ? 'gives its owner and permissions' : 'stays when its owner cannot be kept'}',
      () async {
        const path = '/etc/app.conf';
        const Rights open = (mode: 0x1b6, user: 1, group: 1), private = (mode: 0x180, user: 7, group: 8);
        final server = ServerWithOwners({path: 'old'}, {path: open}, mayGiveAway: mayGiveAway);
        final store = storeOn(server);
        final first = await store.draft(path, replaces: await store.info(path));
        expect(server.rights[first.path], open);
        server
          ..files[path] = 'newer'
          ..rights[path] = private;
        final approvedLast = await store.info(path);
        final commit = store.commit(first.goingTo(path, replaces: approvedLast), 0);
        if (mayGiveAway) {
          await commit;
          expect(
            [server.files, server.rights],
            [
              {path: ''},
              {path: private},
            ],
          );
        } else {
          await expectLater(
            commit,
            throwsA(isA<FileProblemException>().having((e) => e.problem, 'problem', FileProblem.denied)),
          );
          expect((server.files[path], server.rights[path]), ('newer', private));
          expect(
            (await store.draft(path, replaces: approvedLast)).inPlace,
            isTrue,
            reason: 'trying again writes into it',
          );
        }
      },
    );
  }

  test('a file approved last gives its permissions also after an earlier try to replace was cut off', () async {
    const path = '/etc/app.conf';
    const Rights private = (mode: 0x180, user: 1, group: 1), open = (mode: 0x1a4, user: 1, group: 1);
    final server = ServerWithOwners({path: 'old'}, {path: private});
    final store = storeOn(server);
    final first = await store.draft(path, replaces: await store.info(path));

    server
      ..files[path] = 'newer'
      ..rights[path] = open
      ..refusesToRename.add(first.path);
    final second = first.goingTo(path, replaces: await store.info(path));
    await expectLater(store.commit(second, 0), throwsA(isA<FileProblemException>()));
    expect(server.rights[first.path], open);

    server
      ..files[path] = 'the newest'
      ..rights[path] = private
      ..refusesToRename.clear();
    await store.commit(second.goingTo(path, replaces: await store.info(path)), 0);
    expect((server.files[path], server.rights[path]), ('', private));
  });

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
