import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../files/entry.dart';
import '../local/local_names.dart';

class PickedFile {
  const PickedFile(this.name, this.size, this.read);

  final String name;
  final int? size;
  final Stream<List<int>> Function() read;
}

abstract class LocalFiles {
  const LocalFiles();

  Future<List<PickedFile>> pickToUpload();

  Future<File> downloadTarget(String name);

  Future<String?> keep(File downloaded, String name);

  Future<String?> save(String name, Stream<List<int>> contents) async {
    final file = await downloadTarget(name);
    try {
      final copy = await file.open(mode: FileMode.write);
      try {
        await for (final piece in contents) {
          await copy.writeFrom(piece);
        }
      } finally {
        await copy.close();
      }
    } catch (_) {
      if (file.existsSync()) await file.delete().catchError((_) => file);
      rethrow;
    }
    return keep(file, name);
  }
}

Future<String?> saveTextFile(LocalFiles files, String name, String text) async {
  final file = await files.downloadTarget(name);
  try {
    await file.writeAsString(text, flush: true);
  } on FileSystemException {
    if (file.existsSync()) await file.delete().catchError((_) => file);
    rethrow;
  }
  return files.keep(file, name);
}

class DeviceFiles extends LocalFiles {
  const DeviceFiles();

  @override
  Future<List<PickedFile>> pickToUpload() async {
    final files = await FilePicker.pickFiles();
    return [for (final f in files) PickedFile(f.name, await f.length(), f.readAsByteStream)];
  }

  @override
  Future<File> downloadTarget(String remoteName) async {
    final name = localNameFor(remoteName);
    if (Platform.isAndroid) {
      final dir = await (await getTemporaryDirectory()).createTemp('saving-');
      return File('${dir.path}${Platform.pathSeparator}$name');
    }
    final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    return _unused(dir, name);
  }

  @override
  Future<String?> keep(File downloaded, String name) async {
    if (!Platform.isAndroid) return downloaded.path;
    try {
      final uri = await FilePicker.saveFile(
        fileName: name,
        bytes: await downloaded.readAsBytes(),
        mimeType: 'application/octet-stream',
      );
      return uri == null ? null : name;
    } finally {
      await downloaded.parent.delete(recursive: true);
    }
  }

  @override
  Future<String?> save(String name, Stream<List<int>> contents) async {
    if (!Platform.isAndroid) return super.save(name, contents);
    final bytes = BytesBuilder(copy: false);
    await contents.forEach(bytes.add);
    final uri = await FilePicker.saveFile(
      fileName: name,
      bytes: bytes.takeBytes(),
      mimeType: 'application/octet-stream',
    );
    return uri == null ? null : name;
  }

  static File _unused(Directory dir, String name) {
    final sep = Platform.pathSeparator;
    var candidate = File('${dir.path}$sep$name');
    for (var i = 2; candidate.existsSync(); i++) {
      candidate = File('${dir.path}$sep${numberedName(name, i)}');
    }
    return candidate;
  }
}
