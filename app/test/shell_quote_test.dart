import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/shell_quote.dart';

void main() {
  const names = [
    'plain.txt',
    'two words',
    "it's",
    r'$HOME `id` "x" \n !!',
    '-rf',
    '~',
    '*?[a]{b,c}',
    '# & ; | > < ( )',
    'a\nb\tc',
    '\x1b[31mred\x03',
    'e\u0301',
  ];

  test('a shell takes each quoted name for exactly that name', () async {
    for (final shell in ['sh', 'bash']) {
      for (final name in names) {
        if (shell == 'sh' && name.contains(RegExp(r'[\x00-\x1f]'))) continue;
        final ran = await Process.run(shell, ['-c', 'printf %s ${quoteForShell(name)}']);
        expect(ran.stdout, name, reason: '$shell: ${quoteForShell(name)}');
      }
    }
  });

  test('no control character is typed as itself', () {
    for (final name in names) {
      expect(quoteForShell(name), isNot(matches(RegExp(r'[\x00-\x1f\x7f]'))));
    }
  });

  test('the editor is the chosen one, else the one of the server, else vi', () async {
    expect(editorCommand('nano -w', '/srv/a b'), "nano -w '/srv/a b'");
    Future<Object?> run({required Map<String, String> environment}) async => (await Process.run(
      'sh',
      ['-c', editorCommand(null, "/srv/it's here")],
      environment: {...environment, 'PATH': Platform.environment['PATH']!},
      includeParentEnvironment: false,
    )).stdout;
    expect(await run(environment: {'EDITOR': 'printf %s,%s chosen'}), "chosen,/srv/it's here");
    final folder = await Directory.systemTemp.createTemp('tildeck-vi');
    addTearDown(() => folder.delete(recursive: true));
    final vi = File('${folder.path}/vi')..writeAsStringSync('#!/bin/sh\nprintf "vi %s" "\$1"');
    await Process.run('chmod', ['+x', vi.path]);
    final ran = await Process.run(
      'sh',
      ['-c', editorCommand('  ', '/srv/x')],
      environment: {'PATH': '${folder.path}:${Platform.environment['PATH']}'},
      includeParentEnvironment: false,
    );
    expect(ran.stdout, 'vi /srv/x');
  });

  test('a name cannot end its quotes in fish, where a backslash works inside them', () {
    expect(quoteForShell(r'a\'), r"'a'\\''");
  });

  test('PowerShell on a server runs nothing that stands in a name', () {
    expect(quoteForRemoteWindows('/C:/me/\$(reboot) \u201d;`a.txt'), '"C:\\me\\`\$(reboot) `\u201d;``a.txt"');
    expect(quoteForRemoteWindows('/C:/me/a.txt'), r'C:\me\a.txt');
  });

  test('Windows and WSL paths', () {
    expect(quoteForPowerShell('C:\\it\u2019s'), "'C:\\it\u2019\u2019s'");
    expect(quoteForRemoteWindows('/C:/Users/me/a b.txt'), r'"C:\Users\me\a b.txt"');
    expect(pathInWsl(r'D:\'), '/mnt/d/');
    expect(pathInWsl(r'\\wsl$\Ubuntu'), '/');
    expect(pathInWsl(r'\\server\share'), r'\\server\share');
  });
}
