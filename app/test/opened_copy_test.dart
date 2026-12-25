import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/opened_copy.dart';
import 'package:tildeck/ssh/file_browser.dart';

import 'fake_files.dart';

const _path = '/etc/app/app.conf';

void main() {
  late FakeServer server;
  late OpenedCopy copy;

  setUp(() async {
    server = FakeServer({_path: 'port=80'})..takesNoNewFiles = true;
    final browser = FakeServerBrowser(server);
    final temporary = await Directory.systemTemp.createTemp('tildeck-copy');
    addTearDown(() => temporary.delete(recursive: true));
    addTearDown(browser.dispose);
    copy = (await OpenedCopy.open(browser, server.entries[_path]!, temporary))!;
    addTearDown(copy.close);
    await copy.file.writeAsString('port=8080');

    final gate = server.writesWaitFor = Completer();
    final cutOff = copy.check();
    while (server.textOf(_path).isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    server.refuses[_path] = FileProblem.noSpace;
    gate.complete();
    await cutOff;
    expect((copy.state, copy.version.halfWritten), (CopyState.failed, true));
    server
      ..refuses.clear()
      ..writesWaitFor = null;
  });

  test('a copy whose save was cut off never replaces a later change unasked', () async {
    server.addFile(_path, 'put right by someone else');
    await copy.upload();
    expect((copy.state, server.textOf(_path)), (CopyState.changedOnServer, 'put right by someone else'));
    server.addFile(_path, 'and changed once more');
    await copy.upload(approved: true);
    expect((copy.state, server.textOf(_path)), (CopyState.changedOnServer, 'and changed once more'));
    await copy.upload(approved: true);
    expect((copy.state, server.textOf(_path)), (CopyState.uploaded, 'port=8080'));
    expect(copy.version.halfWritten, isFalse);
  });

  test('a copy whose file is gone after a cut off save can still be saved', () async {
    server
      ..takesNoNewFiles = false
      ..entries.remove(_path);
    await copy.upload();
    expect((copy.state, copy.problem), (CopyState.failed, FileProblem.notFound));
    await copy.upload(approved: true);
    expect((copy.state, server.textOf(_path)), (CopyState.uploaded, 'port=8080'));
  });
}
