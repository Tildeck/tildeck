import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/files_platform.dart';
import 'package:tildeck/local/local_browser.dart';
import 'package:tildeck/local/local_names.dart';
import 'package:tildeck/ssh/file_browser.dart';

import 'fake_files.dart';

void main() {
  test('a path typed on Windows: whole, a drive, a network share, or from the open folder', () {
    const here = r'C:\Users\me';
    for (final (typed, opened) in [
      (r'D:\Work', r'D:\Work'),
      ('d:', r'd:\'),
      ('C:/Users/me/x', r'C:\Users\me\x'),
      (r'\\nas\share', r'\\nas\share'),
      (r'\\nas\share\films\..\music', r'\\nas\share\music'),
      (r'\\nas\share\..\..', r'\\nas\share'),
      ('docs', r'C:\Users\me\docs'),
      (r'..\other', r'C:\Users\other'),
      (r'..\..\..\..', r'C:\'),
      (r'\Windows', r'C:\Windows'),
    ]) {
      expect(resolveWindows(here, typed), opened, reason: typed);
    }
  });

  test('up from a folder stops at its drive or its network share', () {
    expect(windowsParentOf(r'C:\Users\me'), r'C:\Users');
    expect(windowsParentOf(r'C:\Users'), r'C:\');
    expect(windowsParentOf(r'C:\'), r'C:\');
    expect(windowsParentOf(r'\\nas\share\films'), r'\\nas\share');
    expect(windowsParentOf(r'\\nas\share'), r'\\nas\share');
  });

  test('the drives there are', () {
    expect(drivesOf(0x0100000c), [r'C:\', r'D:\', r'Y:\']);
  });

  test('a second name keeps its extension', () {
    expect(numberedName('report.txt', 2), 'report (2).txt');
    expect(numberedName('.bashrc', 2), '.bashrc (2)');
    expect(numberedName('v1.4', 2, isDirectory: true), 'v1.4 (2)');
  });

  test('programs and scripts from a server are never opened straight away', () {
    for (final name in [
      'setup.EXE',
      'run.bat',
      'x.ps1',
      'link.lnk',
      'install.sh',
      'page.hta',
      'tool.py',
      'x.pyz',
      'a.rdp',
      'b.docm',
    ]) {
      expect(isRunnable(name), isTrue, reason: name);
    }
    expect(isRunnable('report.pdf'), isFalse);
  });

  test('a program is known also when its whole name is the ending, but a name without a dot is no program', () {
    for (final name in ['.bat', '.CMD', '.exe', '.lnk']) {
      expect(isRunnable(name), isTrue, reason: name);
    }
    for (final name in ['bat', 'sh', '.bashrc', '.']) {
      expect(isRunnable(name), isFalse, reason: name);
    }
  });

  group('a folder', () {
    late FakeServer server;
    late FakeServerBrowser browser;

    setUp(() async {
      server = FakeServer(
        {
          '/home/deploy/b.log': 'bb',
          '/home/deploy/a.txt': 'aaaa',
          '/home/deploy/c.txt': 'c',
          '/home/deploy/.hidden': 'h',
        },
        ['/home/deploy/zoo'],
      );
      browser = FakeServerBrowser(server);
      await browser.start();
    });

    List<String> shown() => [for (final entry in browser.entries) entry.name];

    test('sorts by each column and the other way round, folders always first', () {
      expect(shown(), ['zoo', 'a.txt', 'b.log', 'c.txt']);
      browser.setSortBy(SortBy.name);
      expect(shown(), ['zoo', 'c.txt', 'b.log', 'a.txt']);
      browser.setSortBy(SortBy.size);
      expect(shown(), ['zoo', 'a.txt', 'b.log', 'c.txt']);
      browser.setSortBy(SortBy.kind);
      expect(shown(), ['zoo', 'b.log', 'a.txt', 'c.txt']);
      browser.setSortBy(SortBy.modified);
      expect(shown(), ['zoo', 'c.txt', 'a.txt', 'b.log']);
    });

    test('filters by a part of the name, until another folder opens', () async {
      browser.setFilter('TXT');
      expect(shown(), ['a.txt', 'c.txt']);
      await browser.open('/home/deploy/zoo');
      await browser.up();
      expect(shown(), ['zoo', 'a.txt', 'b.log', 'c.txt']);
    });

    test('remembers the folders opened, the last one first', () async {
      await browser.goTo('zoo');
      await browser.goTo('/');
      expect(browser.recent, ['/', '/home/deploy/zoo', '/home/deploy']);
    });

    test('takes no path as a name, and renames over nothing', () async {
      await browser.createFolder('../up');
      expect(browser.problem, FileProblem.badName);
      await browser.rename(browser.entries[1], 'c.txt');
      expect(browser.problem, FileProblem.exists);
      expect(server.textOf('/home/deploy/c.txt'), 'c');
      await browser.rename(browser.entries[1], 'd.txt');
      expect(shown(), ['zoo', 'b.log', 'c.txt', 'd.txt']);
    });

    test('deletes a folder with everything in it, and only the link where one points out', () async {
      server
        ..addFile('/home/deploy/zoo/lion.txt', 'l')
        ..addFile('/home/deploy/zoo/cave/bear.txt', 'b')
        ..addFile('/srv/kept.txt', 'k')
        ..addFolder('/home/deploy/zoo/out', link: true);
      await browser.delete(browser.entries.first);
      expect(browser.problem, isNull);
      expect(server.entries.keys.where((path) => path.contains('zoo')), isEmpty);
      expect(server.textOf('/srv/kept.txt'), 'k');
    });

    test('keeps its place after the connection drops, and reconnects there', () async {
      await browser.goTo('zoo');
      server.drop();
      expect((browser.dropped, browser.path), (true, '/home/deploy/zoo'));
      await browser.refresh();
      expect((browser.problem, browser.path), (FileProblem.disconnected, '/home/deploy/zoo'));
      server.online = true;
      await browser.reconnect();
      expect((browser.dropped, browser.problem, browser.path), (false, null, '/home/deploy/zoo'));
    });
  });
}
