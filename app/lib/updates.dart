import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'update_installer.dart';

final projectPage = Uri.parse('https://github.com/Tildeck/tildeck');
final releasesPage = Uri.parse('https://github.com/Tildeck/tildeck/releases/latest');
final _latestRelease = Uri.parse('https://api.github.com/repos/Tildeck/tildeck/releases/latest');

const developmentVersion = '0.0.0';

bool isNewerVersion(String candidate, String current) {
  final a = _parse(candidate), b = _parse(current);
  if (a == null || b == null) return false;
  for (var i = 0; i < 3; i++) {
    if (a.numbers[i] != b.numbers[i]) return a.numbers[i] > b.numbers[i];
  }
  return !a.early && b.early;
}

({List<int> numbers, bool early})? _parse(String version) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(-[^+]*)?').firstMatch(version.trim());
  if (m == null) return null;
  return (numbers: [for (var i = 1; i <= 3; i++) int.parse(m.group(i)!)], early: m.group(4) != null);
}

enum UpdateState { idle, checking, current, available, failed }

class UpdateChecker extends ChangeNotifier {
  UpdateChecker({
    required this.version,
    this.client,
    this.resolveFile,
    this.installer,
    this.releaseBuild = kReleaseMode,
    this.clock = DateTime.now,
  });

  final String version;
  final http.Client? client;
  final DateTime Function() clock;

  final Future<File> Function()? resolveFile;
  final UpdateInstaller? installer;

  static const every = Duration(days: 1);

  UpdateState state = UpdateState.idle;

  String? available;
  ReleaseSetup? _setup;

  ReleaseSetup? get setup => installer == null || state != UpdateState.available ? null : _setup;

  DateTime? _lastCheck;
  bool _loaded = false;

  final bool releaseBuild;

  bool get isRelease => releaseBuild && version != developmentVersion;

  static Future<String> versionOf(AssetBundle bundle) async {
    final text = await bundle.loadString('pubspec.yaml');
    final line = RegExp(r'^version:\s*([^\s+]+)', multiLine: true).firstMatch(text);
    return line?.group(1) ?? developmentVersion;
  }

  Future<bool> checkIfDue() async {
    await _load();
    final last = _lastCheck;
    if (last != null && !last.isAfter(clock()) && clock().difference(last) < every) return false;
    if (state == UpdateState.checking) return false;
    await check();
    if (state == UpdateState.failed) _set(UpdateState.idle);
    return state == UpdateState.available;
  }

  Future<void> check() async {
    if (state == UpdateState.checking) return;
    _set(UpdateState.checking);
    _lastCheck = clock();
    await _save();
    final requests = client ?? http.Client();
    try {
      final response = await requests
          .get(_latestRelease, headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'Tildeck'})
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw HttpException('${response.statusCode}');
      final release = jsonDecode(response.body) as Map<String, dynamic>;
      final tag = release['tag_name'] as String;
      final latest = tag.startsWith('v') ? tag.substring(1) : tag;
      final newer = isNewerVersion(latest, version);
      available = newer ? latest : null;
      _setup = newer ? ReleaseSetup.of(release, latest) : null;
      _set(newer ? UpdateState.available : UpdateState.current);
    } catch (_) {
      _set(UpdateState.failed);
    } finally {
      if (client == null) requests.close();
    }
  }

  void _set(UpdateState value) {
    state = value;
    notifyListeners();
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await resolveFile?.call();
      if (file == null || !await file.exists()) return;
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      _lastCheck = DateTime.tryParse(json['last_check'] as String? ?? '');
    } catch (_) {
      _lastCheck = null;
    }
  }

  Future<void> _save() async {
    try {
      final file = await resolveFile?.call();
      await file?.writeAsString(jsonEncode({'last_check': _lastCheck?.toUtc().toIso8601String()}));
    } on FileSystemException {
      return;
    }
  }
}

class UpdateScope extends InheritedNotifier<UpdateChecker> {
  const UpdateScope({super.key, required UpdateChecker? updates, required super.child}) : super(notifier: updates);

  static UpdateChecker? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<UpdateScope>()?.notifier;
}
