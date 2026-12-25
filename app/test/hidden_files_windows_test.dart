import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';

void main() {
  test('a file that Windows hides counts as hidden', () async {
    final folder = await Directory.systemTemp.createTemp('tildeck-hidden');
    addTearDown(() => folder.delete(recursive: true));
    for (final name in ['shown.txt', 'marked.txt', '.dotted']) {
      await File('${folder.path}\\$name').writeAsString(name);
    }
    await Directory('${folder.path}\\AppData').create();
    for (final name in ['marked.txt', 'AppData']) {
      expect((await Process.run('attrib', ['+h', '${folder.path}\\$name'])).exitCode, 0);
    }
    final listed = await LocalStore.instance.list(folder.path);
    expect(
      {
        for (final entry in listed)
          if (entry.isHidden) entry.name,
      },
      {'marked.txt', 'AppData', '.dotted'},
    );
  }, skip: Platform.isWindows ? null : 'Windows only');
}
