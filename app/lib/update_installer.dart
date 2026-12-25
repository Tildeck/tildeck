import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart' show SHA256Digest;

class ReleaseSetup {
  const ReleaseSetup({required this.version, required this.url, required this.size, required this.sha256});

  static final _digest = RegExp(r'^sha256:([0-9a-f]{64})$');
  static const _downloads = '/Tildeck/tildeck/releases/download/';

  static ReleaseSetup? of(Map<String, dynamic> release, String version) {
    final name = 'tildeck-$version-windows-x64-setup.exe';
    final assets = release['assets'];
    if (assets is! List) return null;
    for (final asset in assets) {
      if (asset case {
        'name': final String given,
        'browser_download_url': final String address,
        'size': final int size,
        'digest': final String digest,
      } when given == name) {
        final url = Uri.tryParse(address);
        final sha256 = _digest.firstMatch(digest.toLowerCase())?.group(1);
        if (url == null || sha256 == null || size <= 0) return null;
        final fromTheProject = url.origin == 'https://github.com' && url.path.startsWith(_downloads);
        return fromTheProject ? ReleaseSetup(version: version, url: url, size: size, sha256: sha256) : null;
      }
    }
    return null;
  }

  final String version;
  final Uri url;
  final int size;
  final String sha256;
}

enum UpdateProblem { download, mismatch, notSaved, notStarted }

class UpdateException implements Exception {
  const UpdateException(this.problem);

  final UpdateProblem problem;
}

class UpdateInstaller {
  UpdateInstaller({required this.folder, this.client, this.launch = _launch});

  static bool get installedHere =>
      Platform.isWindows && File('${File(Platform.resolvedExecutable).parent.path}\\unins000.exe').existsSync();

  final Future<Directory> Function() folder;
  final http.Client? client;
  final Future<void> Function(String program, List<String> arguments) launch;

  static const _mostRedirects = 5;
  static const _longestSilence = Duration(seconds: 30);

  static Future<void> _launch(String program, List<String> arguments) =>
      Process.start(program, arguments, mode: ProcessStartMode.detached);

  Future<void> clear() async {
    final dir = await folder();
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<File> download(
    ReleaseSetup setup, {
    required void Function(int received) onProgress,
    required bool Function() stopped,
  }) async {
    final requests = client ?? http.Client();
    final File file;
    try {
      final dir = await (await (await folder()).create(recursive: true)).createTemp();
      file = File('${dir.path}${Platform.pathSeparator}tildeck-setup.exe');
    } on FileSystemException {
      throw const UpdateException(UpdateProblem.download);
    }
    try {
      final response = await _ask(requests, setup.url);
      final out = await file.open(mode: FileMode.writeOnly);
      var received = 0;
      try {
        await for (final chunk in response.stream.timeout(_longestSilence)) {
          if (stopped()) throw const UpdateException(UpdateProblem.download);
          received += chunk.length;
          if (received > setup.size) throw const UpdateException(UpdateProblem.mismatch);
          await out.writeFrom(chunk);
          onProgress(received);
        }
      } finally {
        await out.close();
      }
      if (received < setup.size) throw const UpdateException(UpdateProblem.download);
      await _check(file, setup);
      return file;
    } on UpdateException {
      await discard(file);
      rethrow;
    } catch (_) {
      await discard(file);
      throw const UpdateException(UpdateProblem.download);
    } finally {
      if (client == null) requests.close();
    }
  }

  static Future<http.StreamedResponse> _ask(http.Client requests, Uri from) async {
    var url = from;
    for (var i = 0; i <= _mostRedirects; i++) {
      if (url.scheme != 'https') break;
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers['User-Agent'] = 'Tildeck'
        ..headers['Accept-Encoding'] = 'identity';
      final response = await requests.send(request).timeout(_longestSilence);
      if (response.statusCode == 200) return response;
      await response.stream.drain<void>().timeout(_longestSilence);
      final next = response.headers['location'];
      if (response.statusCode < 300 || response.statusCode >= 400 || next == null) break;
      url = url.resolve(next);
    }
    throw const UpdateException(UpdateProblem.download);
  }

  static Future<void> _check(File file, ReleaseSetup setup) async {
    final digest = SHA256Digest();
    await for (final piece in file.openRead()) {
      digest.update(Uint8List.fromList(piece), 0, piece.length);
    }
    final sum = Uint8List(digest.digestSize);
    digest.doFinal(sum, 0);
    final sha256 = [for (final byte in sum) byte.toRadixString(16).padLeft(2, '0')].join();
    if (sha256 != setup.sha256) throw const UpdateException(UpdateProblem.mismatch);
  }

  Future<void> start(File file, ReleaseSetup setup) async {
    try {
      await _check(file, setup);
      await launch(file.path, const ['/SILENT', '/TILDECKUPDATE=yes']);
    } on UpdateException {
      await discard(file);
      rethrow;
    } catch (_) {
      await discard(file);
      throw const UpdateException(UpdateProblem.notStarted);
    }
  }

  Future<void> discard(File setup) async {
    try {
      await setup.parent.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }
}
