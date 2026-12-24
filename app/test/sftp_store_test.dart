import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/sftp_store.dart';
import 'package:tildeck/ssh/file_browser.dart';

class ServerThatNeverReplaces implements SftpClient {
  ServerThatNeverReplaces(this.files);

  final Map<String, String> files;
  final refusesToRename = <String>{};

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
  Future<void> remove(String filename) async {
    if (files.remove(filename) == null) _refuse(SftpStatusCode.noSuchFile);
  }

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const draft = Draft('/etc/.tildeck-0123456789ab.part', '/etc/app.conf');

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
      store.commit(draft, 3, replace: true),
      throwsA(isA<FileProblemException>().having((e) => e.problem, 'problem', FileProblem.failed)),
    );
    expect(server.files, {'/etc/app.conf': 'old', draft.path: 'new'});
    await store.discard(draft);
    expect(server.files, {'/etc/app.conf': 'old'});
  });

  test('there a file is replaced, and nothing is left beside it', () async {
    final server = ServerThatNeverReplaces({'/etc/app.conf': 'old', draft.path: 'new'});
    await storeOn(server).commit(draft, 3, replace: true);
    expect(server.files, {'/etc/app.conf': 'new'});
  });

  test('there a file that is gone meanwhile is written again', () async {
    final server = ServerThatNeverReplaces({draft.path: 'new'});
    await storeOn(server).commit(draft, 3, replace: true);
    expect(server.files, {'/etc/app.conf': 'new'});
  });
}
