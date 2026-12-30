import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../vault/outside_text.dart';
import 'server_usage.dart';
import 'shell_quote.dart';

const _scanScript = r'''
[ -r /proc/mounts ] && command -v du >/dev/null && command -v awk >/dev/null || exit;
{ renice -n 19 -p $$; ionice -c 3 -p $$; } >/dev/null 2>&1;
disk=$1; least=$2; as=; export LC_ALL=C;
if [ "$(id -u)" != 0 ] && sudo -n du -xak /dev/null </dev/null >/dev/null 2>&1; then as="sudo -n"; fi;
found=; volume=; set -- "$disk";
for pass in find add; do
while read -r device at type more; do
at=$(printf %b "$at");
case $type in zfs) device=${device%%/*} ;; btrfs) ;; *) device= ;; esac;
case $pass in
find) if [ "$at" = "$disk" ]; then found=yes; volume=$device; fi ;;
add) if [ "$volume" ] && [ "$device" = "$volume" ]; then case $at in
*/.snapshots|"$disk") ;;
*) set -- "$@" "$at" ;;
esac; fi ;;
esac;
done </proc/mounts;
done;
[ "$found" ] || exit;
{ { printf "root %s\n" "$@" >&3;
{ $as du -xak "$@" 2>&1 >&3 || [ $? -lt 128 ] || echo "du: killed"; } | awk "/^du: / && index(\$0, \"No such file\") == 0 { n = 1 } END { if (n) print \"unread\" }" >&3; } 3>&1; } | awk -v least="$least" "
/^root / { roots[substr(\$0, 6)] = 1; print; next }
/^[0-9]+\t\// {
at = index(\$0, \"\t\"); size = substr(\$0, 1, at - 1) + 0; path = substr(\$0, at + 1);
isFolder = path in roots || index(last, path \"/\") == 1; last = path;
if (isFolder == 0) seen += size;
if (size >= least || path in roots) printf \"%s %.0f %s\n\", isFolder ? \"folder\" : \"file\", size, path;
if (++count % 5000 == 0) { printf \"seen %.0f\n\", seen; fflush() } }
\$0 == \"unread\" { print }
END { print \"done\" }" &
read -r stop;
kill $! 2>/dev/null''';

const _bytesInKilobyte = 1024;
const _partsShown = 5000;

String diskScanCommand(DiskUse disk) =>
    "exec sh -c '${_scanScript.replaceAll('\n', ' ')}' sh "
    '${quoteForShell(disk.mount)} ${disk.used ~/ _bytesInKilobyte ~/ _partsShown}';

class DiskItem {
  DiskItem(this.path, {required this.size, required this.isFolder});

  final String path;
  final bool isFolder;
  int size;
  String name = '';
  final items = <DiskItem>[];

  late final int others = size - items.fold(0, (sum, item) => sum + item.size);
}

final _item = RegExp(r'^(folder|file) (\d+) (/.*)$');
final _root = RegExp(r'^root (/.*)$');

String _parentOf(String path) {
  final cut = path.lastIndexOf('/');
  return cut <= 0 ? '/' : path.substring(0, cut);
}

DiskItem? parseDiskItems(List<String> lines, {required String disk}) {
  final items = <String, DiskItem>{
    for (final line in lines)
      if (_item.firstMatch(line) case final found?)
        found[3]!: DiskItem(found[3]!, size: int.parse(found[2]!) * _bytesInKilobyte, isFolder: found[1] == 'folder'),
  };
  final roots = {for (final line in lines) ?_root.firstMatch(line)?[1]};
  DiskItem? folderOf(DiskItem item) {
    var path = item.path;
    while (path != disk && path != '/') {
      path = _parentOf(path);
      if (items[path] case final folder?) return folder;
    }
    return item.path != disk && roots.contains(item.path) ? items[disk] : null;
  }

  final mounted = [
    for (final path in roots)
      if (items[path] case final item?) (item: item, size: item.size),
  ];
  for (final (:item, :size) in mounted) {
    for (var folder = folderOf(item); folder != null; folder = folderOf(folder)) {
      folder.size += size;
    }
  }
  for (final item in items.values) {
    final folder = folderOf(item);
    if (folder == null) continue;
    final above = folder.path == '/' ? '/' : '${folder.path}/';
    item.name = withoutControls(item.path.startsWith(above) ? item.path.substring(above.length) : item.path);
    folder.items.add(item);
  }
  for (final item in items.values) {
    item.items.sort((a, b) => b.size.compareTo(a.size));
  }
  return items[disk];
}

enum ScanState { running, done, failed, noChannel }

class DiskScan extends ChangeNotifier {
  DiskScan(this.disk, Stream<String> lines) {
    _reading = lines.listen(
      _heard,
      onError: (Object e) => _end(e is SSHChannelOpenError ? ScanState.noChannel : ScanState.failed),
      onDone: () => _end(ScanState.failed),
    );
  }

  final DiskUse disk;
  late final StreamSubscription<String> _reading;
  final _lines = <String>[];

  ScanState state = ScanState.running;
  int seen = 0;
  bool isPartial = false;
  DiskItem? root;
  final opened = <DiskItem>[];

  static final _seen = RegExp(r'^seen (\d+)$');

  void _heard(String line) {
    if (_seen.firstMatch(line) case final found?) {
      seen = int.parse(found[1]!) * _bytesInKilobyte;
      notifyListeners();
    } else if (line == 'done') {
      isPartial = _lines.contains('unread');
      root = parseDiskItems(_lines, disk: disk.mount);
      _end(root == null ? ScanState.failed : ScanState.done);
    } else {
      _lines.add(line);
    }
  }

  void _end(ScanState state) {
    if (this.state != ScanState.running) return;
    this.state = state;
    _lines.clear();
    _reading.cancel().ignore();
    notifyListeners();
  }

  @override
  void dispose() {
    _reading.cancel().ignore();
    super.dispose();
  }
}
