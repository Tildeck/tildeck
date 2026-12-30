import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/disk_scan.dart';

String _tree(DiskItem item) =>
    '${item.name}:${item.size ~/ 1024}${item.items.isEmpty ? '' : '(${item.items.map(_tree).join(' ')})'}';

void main() {
  test('folders and files are ordered by size inside the folder that holds them', () {
    final root = parseDiskItems([
      'file 30 /srv/a b/big file',
      'folder 40 /srv/a b',
      'folder 90 /srv',
      'folder 100 /usr',
      'folder 200 /',
    ], disk: '/')!;
    expect(_tree(root), ':200(usr:100 srv:90(a b:40(big file:30)))');
    expect((root.others ~/ 1024, root.items.last.others ~/ 1024), (10, 50));
  });

  test('volumes of the same disk count in the folders above them', () {
    final root = parseDiskItems([
      'root /data',
      'root /data/home',
      'root /data/var/lib',
      'root /data/var/lib/docker',
      'root /data/small',
      'folder 9 /data/etc',
      'folder 20 /data',
      'folder 50 /data/home',
      'folder 5 /data/var/lib',
      'folder 70 /data/var/lib/docker',
    ], disk: '/data')!;
    expect(_tree(root), ':145(var/lib:75(docker:70) home:50 etc:9)');
    expect(root.others ~/ 1024, 11);
  });

  test('volumes of the same disk that are mounted beside it are listed with their full path', () {
    final root = parseDiskItems([
      'root /data',
      'root /backup',
      'root /backup/old',
      'folder 20 /data',
      'folder 40 /backup/new',
      'folder 50 /backup',
      'folder 30 /backup/old',
    ], disk: '/data')!;
    expect(_tree(root), ':100(/backup:80(new:40 old:30))');
    final above = parseDiskItems([
      'root /data',
      'root /',
      'folder 20 /data',
      'folder 9 /srv',
      'folder 10 /',
    ], disk: '/data')!;
    expect(_tree(above), ':30(/:10(srv:9))');
  });

  test('a scan that did not reach the disk itself has no answer, and a line of another place is left out', () {
    expect(parseDiskItems(['folder 9 /data/a'], disk: '/data'), isNull);
    final root = parseDiskItems([
      'folder 9 /etc',
      'folder 9 /database',
      'file x',
      '',
      'folder 10 /data',
    ], disk: '/data')!;
    expect(_tree(root), ':10');
  });

  test('a name that would change the look of the list is shown without it', () {
    final root = parseDiskItems(['file 9 /a\u202egpj.exe', 'folder 10 /'], disk: '/')!;
    expect(root.items.single.name, 'agpj.exe');
    expect(root.items.single.path, '/a\u202egpj.exe');
  });
}
