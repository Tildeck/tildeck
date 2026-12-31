import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/file_browser.dart';

import 'fake_files.dart';

class _ChangingServer extends FakeServer {
  _ChangingServer(super.files);

  final afterListing = <String, void Function()>{};
  void Function()? atFirstRemoval;
  final removed = <String>[];

  void _keep(String path) => removed.add(joinRemote(real(parentOf(path)), path.substring(path.lastIndexOf('/') + 1)));

  void replaceByLink(String folder, String target) {
    entries.removeWhere((path, _) => path == folder || path.startsWith('$folder/'));
    contents.removeWhere((path, _) => path.startsWith('$folder/'));
    addLink(folder, target);
  }

  @override
  Future<List<RemoteEntry>> list(String folder) async {
    final found = await super.list(folder);
    afterListing.remove(folder)?.call();
    return found;
  }

  @override
  Future<void> removeFile(String path) async {
    _keep(path);
    await super.removeFile(path);
    final act = atFirstRemoval;
    atFirstRemoval = null;
    act?.call();
  }

  @override
  Future<void> removeFolder(String path) async {
    _keep(path);
    await super.removeFolder(path);
  }
}

void main() {
  late _ChangingServer server;
  late FakeServerBrowser browser;

  Future<void> open(Map<String, String> files) async {
    server = _ChangingServer(files);
    browser = FakeServerBrowser(server);
    addTearDown(browser.dispose);
    await browser.start();
  }

  Future<void> deleteLogs() => browser.delete(browser.entries.singleWhere((entry) => entry.name == 'logs'));

  Iterable<String> removedElsewhere() => server.removed.where((path) => path.startsWith('/srv'));

  test('a folder with folders and links in it is deleted, and what the links lead to stays', () async {
    await open({'/home/deploy/logs/a.log': 'a', '/home/deploy/logs/old/b.log': 'b', '/srv/keep.txt': 'keep'});
    server.addLink('/home/deploy/logs/elsewhere', '/srv');
    await deleteLogs();
    expect(browser.problem, isNull);
    expect(server.namesIn('/home/deploy'), isEmpty);
    expect(removedElsewhere(), isEmpty);
    expect(server.namesIn('/srv'), ['keep.txt']);
  });

  test('Stop keeps a folder that is still being checked', () async {
    await open({});
    server.addFolder('/home/deploy/logs');
    await browser.open('/home/deploy');
    final check = server.infoWaitsFor = Completer();
    final deleting = deleteLogs();
    await pumpEventQueue();
    browser.deleting!.stop();
    check.complete();
    await deleting;
    expect(server.namesIn('/home/deploy'), ['logs']);
  });

  test('a folder reached through a link is deleted', () async {
    await open({'/srv/data/logs/old/a.log': 'a'});
    server.addLink('/home/deploy/data', '/srv/data');
    await browser.open('/home/deploy/data');
    await deleteLogs();
    expect(browser.problem, isNull);
    expect(server.removed, ['/srv/data/logs/old/a.log', '/srv/data/logs/old', '/srv/data/logs']);
  });

  for (final (which, folder, target) in [
    ('the folder', '/home/deploy/logs/old', '/srv/old'),
    ('a folder above it', '/home/deploy/logs', '/srv'),
  ]) {
    test('nothing is deleted elsewhere when $which became a link after it was listed', () async {
      await open({'/home/deploy/logs/old/a.log': 'a', '/srv/old/a.log': 'not yours'});
      server.afterListing['/home/deploy/logs/old'] = () => server.replaceByLink(folder, target);
      await deleteLogs();
      expect(removedElsewhere(), isEmpty);
      expect(browser.problem, FileProblem.changed);
    });
  }

  test('a folder that becomes a link while its files are deleted is left soon after', () async {
    const files = 2000, mostOnTheirWay = 16 * 16;
    await open({
      for (var i = 0; i < files; i++) ...{'/home/deploy/logs/$i.log': 'a', '/srv/$i.log': 'not yours'},
    });
    server.atFirstRemoval = () => server.replaceByLink('/home/deploy/logs', '/srv');
    await deleteLogs();
    expect(removedElsewhere().length, lessThan(mostOnTheirWay));
    expect(browser.problem, FileProblem.changed);
  });
}
