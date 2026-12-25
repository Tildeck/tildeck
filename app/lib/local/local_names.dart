import 'dart:io';

final _reserved = {
  'CON', 'PRN', 'AUX', 'NUL', //
  for (var i = 0; i <= 9; i++) ...['COM$i', 'LPT$i'],
};

String localNameFor(String remote) {
  var name = String.fromCharCodes(
    remote.codeUnits.map((c) => c < 32 || c == 127 || r'<>:"/\|?*'.codeUnits.contains(c) ? 0x5f : c),
  );
  name = name.replaceAllMapped(RegExp(r'[. ]+$'), (m) => '_' * m[0]!.length);
  if (name.isEmpty) return '_';
  if (_reserved.contains(name.split('.').first.toUpperCase())) return '_$name';
  return name;
}

bool isInside(String root, String candidate) {
  String norm(String p) {
    final abs = File(p).absolute.path.replaceAll('\\', '/');
    final trimmed = abs.endsWith('/') && abs.length > 1 ? abs.substring(0, abs.length - 1) : abs;
    return Platform.isWindows ? trimmed.toLowerCase() : trimmed;
  }

  final r = norm(root), c = norm(candidate);
  final parts = c.split('/');
  if (parts.contains('..')) return false;
  return c == r || c.startsWith('$r/');
}

String localNameOf(String path) {
  final trimmed = _withoutTrailingSeparator(path);
  final cut = trimmed.lastIndexOf(Platform.isWindows ? RegExp(r'[\\/]') : '/');
  final name = trimmed.substring(cut + 1);
  return name.isEmpty ? path : name;
}

String folderPathOf(Uri folder, {bool? windows}) {
  final path = folder.toFilePath(windows: windows);
  final trimmed = path.substring(0, path.length - 1);
  return trimmed.isEmpty || trimmed.endsWith(':') ? path : trimmed;
}

String localParentOf(String path) => Platform.isWindows ? windowsParentOf(path) : File(path).absolute.parent.path;

final _windowsRoot = RegExp(r'^(?:[A-Za-z]:\\?|\\\\[^\\]+\\[^\\]+\\?)$');

String windowsParentOf(String path) {
  final normal = path.replaceAll('/', r'\');
  if (_windowsRoot.hasMatch(normal)) return normal;
  final trimmed = normal.endsWith(r'\') ? normal.substring(0, normal.length - 1) : normal;
  final cut = trimmed.lastIndexOf(r'\');
  if (cut <= 0) return normal;
  final above = trimmed.substring(0, cut);
  return above.endsWith(':') ? '$above\\' : above;
}

String _withoutTrailingSeparator(String path) =>
    path.length > 1 && (path.endsWith(Platform.pathSeparator) || path.endsWith('/'))
    ? path.substring(0, path.length - 1)
    : path;
