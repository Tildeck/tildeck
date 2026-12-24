final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f]');
final _drive = RegExp(r'^/[A-Za-z]:');

String? folderFromAddress(String address) {
  final path = RegExp(r'^file://[^/]*(/.*)$').firstMatch(address)?[1];
  if (path == null) return null;
  final String folder;
  try {
    folder = Uri.decodeComponent(path);
  } catch (_) {
    return null;
  }
  if (_controls.hasMatch(folder)) return null;
  return _drive.hasMatch(folder) ? folder.substring(1) : folder;
}
