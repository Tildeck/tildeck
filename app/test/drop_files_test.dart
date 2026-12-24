import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/local/local_shell.dart';
import 'package:tildeck/ui/drop_files.dart';

void main() {
  test('PowerShell gets names it takes whole', () {
    expect(
      droppedPathsInput([r'C:\work\a.txt', r"C:\R&D (new)\it's $5.txt"], LocalShellKind.pwsh),
      r"C:\work\a.txt 'C:\R&D (new)\it''s $5.txt' ",
    );
  });

  test('cmd gets names in double quotes', () {
    expect(droppedPathsInput([r"C:\R&D (new)\it's.txt"], LocalShellKind.cmd), r'''"C:\R&D (new)\it's.txt" ''');
  });

  test('WSL gets the path as Linux sees it', () {
    expect(
      droppedPathsInput([r"C:\R&D (new)\it's.txt", r'\\wsl.localhost\Ubuntu\home\me\a b'], LocalShellKind.wsl),
      r"""'/mnt/c/R&D (new)/it'\''s.txt' '/home/me/a b' """,
    );
  });
}
