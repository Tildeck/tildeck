import 'dart:ffi';
import 'dart:io';

import '../files/file_store.dart';
import '../files/folder_browser.dart';
import 'local_names.dart';

class LocalBrowser extends FolderBrowser {
  LocalBrowser({this.home});

  final String? home;

  @override
  LocalStore get store => LocalStore.instance;

  @override
  Future<void> start() => home == null ? super.start() : open(home!);

  @override
  Future<void> goTo(String typed) => open(resolveLocal(path, typed));
}

String resolveLocal(String? folder, String typed) {
  var target = typed.trim();
  if (target.length > 1 && target.startsWith('"') && target.endsWith('"')) {
    target = target.substring(1, target.length - 1);
  }
  if (Platform.isWindows) return resolveWindows(folder, target);
  if (target == '~' || target.startsWith('~/')) {
    target = '${Platform.environment['HOME'] ?? ''}${target.substring(1)}';
  }
  final whole = target.startsWith('/') || folder == null ? target : LocalStore.instance.join(folder, target);
  return Directory(whole).uri.normalizePath().toFilePath().replaceFirst(RegExp(r'(?<=.)/$'), '');
}

String resolveWindows(String? folder, String typed) {
  final target = typed.replaceAll('/', r'\');
  if (RegExp(r'^[A-Za-z]:$').hasMatch(target)) return '$target\\';
  final whole = RegExp(r'^[A-Za-z]:\\').hasMatch(target) || target.startsWith(r'\\');
  if (whole || folder == null) return _normalWindows(target);
  if (target.startsWith(r'\')) return _normalWindows('${folder.substring(0, 2)}$target');
  return _normalWindows('$folder\\$target');
}

String _normalWindows(String path) {
  final share = RegExp(r'^\\\\[^\\]+\\[^\\]+').firstMatch(path)?[0];
  final root = share ?? path.substring(0, 2);
  final steps = <String>[];
  for (final step in path.substring(root.length).split(r'\')) {
    if (step.isEmpty || step == '.') continue;
    if (step == '..') {
      if (steps.isNotEmpty) steps.removeLast();
    } else {
      steps.add(step);
    }
  }
  return steps.isEmpty ? (share ?? '$root\\') : '$root\\${steps.join(r'\')}';
}

List<String> localDrives() {
  if (!Platform.isWindows) return const ['/'];
  final mask = DynamicLibrary.open(
    'kernel32.dll',
  ).lookupFunction<Uint32 Function(), int Function()>('GetLogicalDrives')();
  return drivesOf(mask);
}

List<String> drivesOf(int mask) => [
  for (var i = 0; i < 26; i++)
    if (mask & (1 << i) != 0) '${String.fromCharCode(0x41 + i)}:\\',
];

String folderLabel(String path, {required bool local}) =>
    local ? localNameOf(path) : path.substring(path.lastIndexOf('/') + 1);
