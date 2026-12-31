import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart' show SftpClient, SftpHandsake;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart';
import 'package:tildeck/files/files_platform.dart';
import 'package:tildeck/files/sftp_store.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/local/local_browser.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/file_browser.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectException, ConnectProblem;
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/phone_look.dart';

final fakeTime = DateTime(2026, 9, 30, 14, 5);

mixin MemoryFiles on FileStore {
  final entries = <String, RemoteEntry>{'/': _entry('/', folder: true)};
  final contents = <String, Uint8List>{};
  final refuses = <String, FileProblem>{};
  String? allRefusedUnder;
  final madeWith = <String, int?>{};
  var online = true;
  var writeOnly = false;
  var takesNoNewFiles = false;
  var homeFolder = '/home/deploy';
  var pieceSize = 1024;
  Completer<void>? writesWaitFor;
  void Function(String path)? whenRead;
  Completer<void>? readsWaitFor;
  Completer<void>? removalsWaitFor;
  Completer<void>? listsWaitFor;
  Completer<void>? draftsWaitFor;
  Completer<void>? infoWaitsFor;
  var writesUntilGate = 0;
  var _clock = 0;

  static RemoteEntry _entry(String path, {bool folder = false, bool link = false, int? size, DateTime? at}) =>
      RemoteEntry(
        name: path.substring(path.lastIndexOf('/') + 1),
        path: path,
        isDirectory: folder,
        isLink: link,
        size: size,
        modified: at ?? fakeTime,
        permissions: folder ? 0x1ed : 0x1a4,
        owner: 'deploy',
        group: 'www',
      );

  void addFolder(String path, {bool link = false}) {
    if (path != '/' && !entries.containsKey(parentOf(path))) addFolder(parentOf(path));
    entries[path] = _entry(path, folder: true, link: link);
  }

  final links = <String, String>{};

  void addLink(String path, String target) {
    if (!entries.containsKey(parentOf(path))) addFolder(parentOf(path));
    links[path] = target;
    final to = entries[real(target)];
    entries[path] = _entry(path, folder: to?.isDirectory ?? false, link: true, size: to?.size);
  }

  String real(String path) {
    for (final MapEntry(key: link, value: target) in links.entries) {
      if (path == link || path.startsWith('$link/')) return real('$target${path.substring(link.length)}');
    }
    return path;
  }

  RemoteEntry? _at(String path) {
    final entry = entries[path] ?? entries[joinRemote(real(parentOf(path)), path.substring(path.lastIndexOf('/') + 1))];
    return entry == null || entry.path == path
        ? entry
        : _entry(path, folder: entry.isDirectory, link: entry.isLink, size: entry.size, at: entry.modified);
  }

  @override
  Future<String> realPath(String path) async {
    _check(path);
    return real(path);
  }

  void addPipe(String path) => entries[path] = RemoteEntry(
    name: path.substring(path.lastIndexOf('/') + 1),
    path: path,
    isDirectory: false,
    isLink: false,
    isSpecial: true,
  );

  void addFile(String path, String text, {int? size}) => addBytes(path, Uint8List.fromList(text.codeUnits), size: size);

  void addBytes(String path, Uint8List bytes, {int? size}) {
    if (!entries.containsKey(parentOf(path))) addFolder(parentOf(path));
    contents[path] = bytes;
    entries[path] = _entry(
      path,
      size: size ?? bytes.length,
      at: fakeTime.add(Duration(seconds: _clock++)),
    );
  }

  String textOf(String path) => String.fromCharCodes(contents[path]!);

  List<String> namesIn(String folder) => [
    for (final path in entries.keys)
      if (path != '/' && parentOf(path) == folder) entries[path]!.name,
  ]..sort();

  void _checkLine() {
    if (!online) throw const FileProblemException(FileProblem.disconnected);
  }

  void _check(String path) {
    reached();
    _checkLine();
    if (refuses[path] case final problem?) throw FileProblemException(problem);
    if (allRefusedUnder case final folder? when path.startsWith(folder)) {
      throw const FileProblemException(FileProblem.denied);
    }
  }

  void reached() {}

  RemoteEntry _known(String path) => _at(path) ?? (throw const FileProblemException(FileProblem.notFound));

  @override
  String join(String folder, String name) => joinRemote(folder, name);

  @override
  String parent(String path) => parentOf(path);

  @override
  String nameKey(String name) => name;

  @override
  Future<String> home() async {
    _check(homeFolder);
    return homeFolder;
  }

  @override
  Future<List<RemoteEntry>> list(String folder) async {
    await listsWaitFor?.future;
    _check(folder);
    _known(folder);
    final there = real(folder);
    return [
      for (final path in entries.keys)
        if (path != '/' && parentOf(path) == there)
          folder == there ? entries[path]! : _at(joinRemote(folder, entries[path]!.name))!,
    ];
  }

  @override
  Future<RemoteEntry?> info(String path) async {
    await infoWaitsFor?.future;
    _check(path);
    return _at(path);
  }

  @override
  Future<void> createFolder(String path, {int? permissions}) async {
    _check(path);
    madeWith[path] = permissions;
    addFolder(path);
  }

  @override
  Future<void> rename(String from, String to) async {
    _check(from);
    _known(from);
    for (final path in entries.keys.where((p) => p == from || p.startsWith('$from/')).toList()) {
      final now = '$to${path.substring(from.length)}';
      final old = entries.remove(path)!;
      entries[now] = _entry(now, folder: old.isDirectory, link: old.isLink, size: old.size, at: old.modified);
      final bytes = contents.remove(path);
      if (bytes != null) contents[now] = bytes;
    }
  }

  @override
  Future<void> removeFile(String path) async {
    await removalsWaitFor?.future;
    _check(path);
    _known(path);
    entries.remove(path);
    contents.remove(path);
  }

  @override
  Future<void> removeFolder(String path) async {
    _check(path);
    if (namesIn(path).isNotEmpty) throw const FileProblemException(FileProblem.failed);
    entries.remove(path);
  }

  @override
  Stream<Uint8List> read(String path, {int offset = 0}) async* {
    if (writeOnly) throw const FileProblemException(FileProblem.denied);
    _check(path);
    _known(path);
    final bytes = contents[real(path)]!;
    whenRead?.call(path);
    for (var i = offset; i < bytes.length; i += pieceSize) {
      _checkLine();
      if (i > offset) await readsWaitFor?.future;
      yield Uint8List.sublistView(bytes, i, i + pieceSize > bytes.length ? bytes.length : i + pieceSize);
    }
  }

  @override
  Future<void> write(
    Draft draft,
    Stream<Uint8List> data, {
    required int offset,
    required void Function(int written) onProgress,
    required StopSignal stop,
  }) async {
    _check(draft.path);
    final kept = contents[draft.path] ?? Uint8List(0);
    final all = BytesBuilder()..add(Uint8List.sublistView(kept, 0, offset));
    var written = 0;
    void keep() => addBytes(draft.path, all.toBytes());
    keep();
    await pump(data, (chunk) async {
      _check(draft.path);
      if (writesWaitFor case final gate? when writesUntilGate-- <= 0) {
        await Future.any([gate.future, _asked(stop)]);
        _check(draft.path);
        if (stop.asked) return;
      }
      all.add(chunk);
      keep();
      onProgress(written += chunk.length);
    }, stop);
  }

  static Future<void> _asked(StopSignal stop) {
    final asked = Completer<void>();
    stop.onAsked(asked.complete);
    return asked.future;
  }

  @override
  Future<Draft> draft(String target, {RemoteEntry? replaces, int? permissions}) async {
    _check(target);
    await draftsWaitFor?.future;
    if (takesNoNewFiles) return Draft(target, target, inPlace: true, replaces: replaces)..mustNotCost(entries[target]);
    return Draft(join(parent(target), draftName()), target, replaces: replaces);
  }

  @override
  Future<RemoteEntry?> leftOf(Draft draft) => info(draft.path);

  @override
  Future<String> commit(Draft draft, int length) async {
    _check(draft.target);
    if (draft.inPlace) return draft.target;
    draft.mustNotCost(entries[draft.target]);
    if (entries.containsKey(draft.target)) await removeFile(draft.target);
    await rename(draft.path, draft.target);
    return draft.target;
  }

  @override
  Future<void> discard(Draft draft) async {
    if (!draft.inPlace && entries.containsKey(draft.path)) await removeFile(draft.path);
  }
}

class FakeLocalStore extends LocalStore with MemoryFiles {
  FakeLocalStore([Map<String, String> files = const {}]) {
    homeFolder = '/me';
    addFolder('/me');
    files.forEach(addFile);
  }
}

class FakeLocalBrowser extends LocalBrowser {
  FakeLocalBrowser(this.store);

  @override
  final FakeLocalStore store;
}

class _FakeSftp implements SftpClient {
  @override
  Future<SftpHandsake> get handshake async => SftpHandsake(3, const {});

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Network {
  bool on = true;
  bool mayReconnect = true;
  ConnectProblem problem = ConnectProblem.unreachable;
  int tries = 0;

  Future<SftpClient> connect() async {
    tries++;
    return on ? _FakeSftp() : throw ConnectException(problem);
  }
}

class FakeServer extends SftpStore with MemoryFiles {
  FakeServer([Map<String, String> files = const {}, List<String> folders = const []])
    : this._(_Network(), files, folders);

  FakeServer._(this._network, Map<String, String> files, List<String> folders)
    : super(_network.connect, autoReconnect: () => _network.mayReconnect) {
    wasConnected = true;
    addFolder('/home/deploy');
    folders.forEach(addFolder);
    files.forEach(addFile);
  }

  var holds = 0;
  ({int free, int total})? free;
  final modes = <String, int>{};

  final _Network _network;

  @override
  bool get online => _network.on;

  @override
  set online(bool value) => _network.on = value;

  set mayReconnect(bool value) => _network.mayReconnect = value;

  int get tries => _network.tries;

  set refusal(ConnectProblem problem) => _network.problem = problem;

  var _dropped = false;

  void drop() {
    _dropped = true;
    online = false;
    lost();
  }

  @override
  void reached() {
    if (_dropped && !super.connected) connect().ignore();
  }

  @override
  bool get connected => online && (!_dropped || super.connected);

  @override
  void hold() {
    holds++;
    super.hold();
  }

  @override
  void release() {
    holds--;
    super.release();
  }

  @override
  int get unsureTail => 0;

  @override
  Future<({int free, int total})?> space(String path) async => free;

  @override
  Future<void> setPermissions(String path, int mode) async => modes[path] = mode;

  @override
  Future<void> setFolderPermissions(String path, int permissions) async => modes[path] = permissions;
}

class FakeServerBrowser extends FileBrowser {
  FakeServerBrowser(this._server) : super(() => throw UnimplementedError());

  final FakeServer _server;

  @override
  FakeServer get store => _server;
}

class FakeFilesPlatform extends FilesPlatform {
  FakeFilesPlatform({this.phone = false, FakeLocalStore? downloads}) : downloads = downloads ?? FakeLocalStore();

  final bool phone;
  final FakeLocalStore downloads;
  Chosen? chosenFiles;
  Chosen? chosenFolder;
  String? program;
  Directory? copies;
  final did = <String>[];

  @override
  bool get isAndroid => phone;

  @override
  bool get hasLocalFiles => !phone;

  @override
  Future<Chosen?> filesToUpload() async => chosenFiles;

  @override
  Future<Chosen?> folderToUpload() async => chosenFolder;

  @override
  Future<DownloadPlace?> downloadPlace(DeviceSettingsStore settings, {bool choose = false}) async =>
      (store: downloads, folder: choose ? '/me/elsewhere' : '/me', label: choose ? '/me/elsewhere' : '/me');

  bool asks = false;

  @override
  Future<bool> asksForDownloadFolder() async => asks;

  @override
  Future<({String address, String name})?> chooseDownloadFolder({String? from}) async =>
      (address: '/me/elsewhere', name: '/me/elsewhere');

  @override
  Future<String?> chooseProgram() async => program;

  @override
  Future<bool> openLocal(String path, {String? program}) async {
    did.add(program == null ? 'open $path' : 'open $path in $program');
    return true;
  }

  @override
  Future<bool> showLocal(String path) async {
    did.add('show $path');
    return true;
  }

  @override
  Future<bool> openResult(Transfer transfer) => openLocal(transfer.result!);

  @override
  Future<Directory> temporary() async => copies ?? (throw const FileSystemException('no temporary folder'));
}

Widget fakeApp(
  Widget home, {
  String locale = 'en',
  Brightness brightness = Brightness.light,
  TargetPlatform? platform,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildTheme(brightness).copyWith(platform: platform),
  locale: Locale(locale),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  builder: (_, child) => PhoneLook(child: child!),
  home: home,
);

void windowOf(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

const deskSize = Size(1280, 800);
const phoneSize = Size(360, 740);

Future<void> waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
  expect(done(), isTrue, reason: 'it took too long');
}
