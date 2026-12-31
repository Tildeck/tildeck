import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart' show SHA256Digest;
import 'package:tildeck/update_installer.dart';
import 'package:tildeck/updates.dart';
import 'package:tildeck/ui/update_dialog.dart';

import 'hosts_support.dart';
import 'shell_harness.dart';
import 'waits.dart';

class FakeReleases extends http.BaseClient {
  FakeReleases(this._server) {
    size = file.length;
    digest = 'sha256:${sha256(file)}';
    _server.listen(_answer);
  }

  static Future<FakeReleases> start() async {
    final releases = FakeReleases(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    addTearDown(() => releases._server.close(force: true));
    return releases;
  }

  final HttpServer _server;
  final _wire = IOClient();
  final asked = <Uri>[];

  List<int> file = List.generate(300 * 1024, (i) => i * 7 % 256);
  late final int size;
  late final String digest;
  String redirectTo = 'https://release-assets.githubusercontent.com/files/setup';

  static String sha256(List<int> bytes) =>
      SHA256Digest().process(Uint8List.fromList(bytes)).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  Map<String, Object?> get release => {
    'tag_name': 'v1.4.0',
    'assets': [
      {'name': 'tildeck-1.4.0.apk', 'browser_download_url': 'https://github.com/x', 'size': 1, 'digest': null},
      {
        'name': 'tildeck-1.4.0-windows-x64-setup.exe',
        'browser_download_url':
            'https://github.com/Tildeck/tildeck/releases/download/v1.4.0/tildeck-1.4.0-windows-x64-setup.exe',
        'size': size,
        'digest': digest,
      },
    ],
  };

  ReleaseSetup get setup => ReleaseSetup.of(release, '1.4.0')!;

  Future<void> _answer(HttpRequest request) async {
    final response = request.response..persistentConnection = false;
    if (request.uri.path.endsWith('/releases/latest')) {
      response.write(jsonEncode(release));
    } else if (request.uri.path.startsWith('/Tildeck/')) {
      response
        ..statusCode = HttpStatus.found
        ..headers.set('location', redirectTo);
    } else {
      response.add(file);
    }
    await response.close();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    asked.add(request.url);
    final wired =
        http.Request(request.method, request.url.replace(scheme: 'http', host: '127.0.0.1', port: _server.port))
          ..followRedirects = request.followRedirects
          ..headers.addAll(request.headers);
    return _wire.send(wired);
  }
}

class _LateInstaller extends UpdateInstaller {
  _LateInstaller({required super.folder, required super.client, required super.launch});

  final arrives = Completer<void>();
  var downloaded = false;

  @override
  Future<File> download(
    ReleaseSetup setup, {
    required void Function(int received) onProgress,
    required bool Function() stopped,
  }) async {
    final file = await super.download(setup, onProgress: onProgress, stopped: () => false);
    downloaded = true;
    await arrives.future;
    return file;
  }
}

void main() {
  late Directory dir;
  late FakeReleases releases;
  late List<(String, List<String>)> started;
  var starts = true;

  setUp(() async {
    HttpOverrides.global = null;
    dir = await Directory.systemTemp.createTemp('tildeck-update');
    releases = await FakeReleases.start();
    started = [];
    starts = true;
  });
  tearDown(() => dir.delete(recursive: true));

  UpdateInstaller installer() => UpdateInstaller(
    folder: () async => dir,
    client: releases,
    launch: (program, arguments) async {
      if (!starts) throw const ProcessException('setup', []);
      started.add((program, arguments));
    },
  );

  Future<File> download([ReleaseSetup? setup]) =>
      installer().download(setup ?? releases.setup, onProgress: (_) {}, stopped: () => false);

  Matcher failsWith(UpdateProblem problem) =>
      throwsA(isA<UpdateException>().having((e) => e.problem, 'problem', problem));

  Iterable<File> leftovers() {
    try {
      return dir.listSync(recursive: true).whereType<File>();
    } on PathNotFoundException {
      return leftovers();
    }
  }

  group('the setup file of a release', () {
    ReleaseSetup? read({String? url, String? digest, String version = '1.4.0'}) {
      final release = releases.release;
      final setup = (release['assets']! as List).last as Map;
      if (url != null) setup['browser_download_url'] = url;
      if (digest != null) setup['digest'] = digest;
      return ReleaseSetup.of(jsonDecode(jsonEncode(release)) as Map<String, dynamic>, version);
    }

    test('is taken with its size and digest', () {
      expect(read()?.size, releases.file.length);
      expect(read()?.sha256, FakeReleases.sha256(releases.file));
    });

    test('is refused from anywhere but the releases of the project, and without a digest', () {
      const path = '/Tildeck/tildeck/releases/download/v1.4.0/tildeck-1.4.0-windows-x64-setup.exe';
      for (final url in [
        'http://github.com$path',
        'https://github.com.example.test$path',
        'https://github.com:8443$path',
        'https://github.com/Someone/tildeck/releases/download/v1.4.0/setup.exe',
        'https://github.com/Tildeck/tildeck/releases/download/../../../../Someone/x/setup.exe',
      ]) {
        expect(read(url: url), isNull, reason: url);
      }
      expect(read(digest: 'sha512:abc'), isNull);
      expect(read(digest: ''), isNull);
      expect(read(version: '1.5.0'), isNull);
      expect(ReleaseSetup.of({'tag_name': 'v1.4.0'}, '1.4.0'), isNull);
    });
  });

  test('the file is downloaded over HTTPS, checked, and started so that the app opens again', () async {
    final progress = <int>[];
    final update = installer();
    final file = await update.download(releases.setup, onProgress: progress.add, stopped: () => false);
    expect(await file.readAsBytes(), releases.file);
    expect(progress.last, releases.file.length);
    expect(releases.asked.map((url) => url.scheme).toSet(), {'https'});
    await update.start(file, releases.setup);
    expect(started.single.$1, file.path);
    expect(started.single.$2, ['/SILENT', '/TILDECKUPDATE=yes']);
    await update.clear();
    expect(dir.existsSync(), isFalse);
    dir.createSync();
  });

  test('a file that is not the published one is deleted', () async {
    final setup = releases.setup;
    releases.file = [...releases.file]..[5] ^= 1;
    await expectLater(download(setup), failsWith(UpdateProblem.mismatch));
    expect(leftovers(), isEmpty);
    releases.file = [...releases.file, 1];
    await expectLater(download(setup), failsWith(UpdateProblem.mismatch));
    expect(leftovers(), isEmpty);
  });

  test('a file that was replaced after the download is not started', () async {
    final file = await download();
    await file.writeAsBytes([...releases.file]..[5] ^= 1);
    await expectLater(installer().start(file, releases.setup), failsWith(UpdateProblem.mismatch));
    expect(started, isEmpty);
    expect(leftovers(), isEmpty);
  });

  test('a file that ends too early, a lost connection, or a way out of HTTPS stops the download', () async {
    final setup = releases.setup;
    releases.file = releases.file.sublist(1);
    await expectLater(download(setup), failsWith(UpdateProblem.download));
    releases.redirectTo = 'http://release-assets.githubusercontent.com/files/setup';
    await expectLater(download(setup), failsWith(UpdateProblem.download));
    releases.redirectTo = 'https://github.com/Tildeck/again';
    await expectLater(download(setup), failsWith(UpdateProblem.download));
    final offline = UpdateInstaller(
      folder: () async => dir,
      client: MockClient((_) async => throw const SocketException('offline')),
    );
    await expectLater(
      offline.download(setup, onProgress: (_) {}, stopped: () => false),
      failsWith(UpdateProblem.download),
    );
    expect(leftovers(), isEmpty);
  });

  group('the update', () {
    var closed = 0;
    var saves = true;
    late OpenWork open;

    Future<void> show(WidgetTester tester) async {
      closed = 0;
      saves = true;
      open = (connections: const [], unsaved: const []);
      await tester.pumpWidget(localized(const Scaffold()));
    }

    void begin(WidgetTester tester, {UpdateInstaller? using}) => showUpdateDialog(
      tester.element(find.byType(Scaffold)),
      installer: using ?? installer(),
      setup: releases.setup,
      closing: (
        openWork: () => open,
        windDown: () async {
          expect(started, isEmpty, reason: 'the installer waits for the app to end');
          if (!saves) throw const FileSystemException('full');
        },
        leave: () async => closed++,
      ),
    );

    testWidgets('goes on by itself when nothing is open', (tester) async {
      await show(tester);
      begin(tester);
      await tester.until(() => closed == 1, 'the app to close');
      expect(started, hasLength(1));
    });

    testWidgets('names what closes, and does nothing when it is cancelled', (tester) async {
      await show(tester);
      open = (connections: ['web', 'db'], unsaved: ['nginx.conf']);
      begin(tester);
      await tester.until(() => find.text('web').evaluate().isNotEmpty, 'the question');
      expect(find.text('db'), findsOneWidget);
      expect(find.text('nginx.conf'), findsOneWidget);
      await tester.tap(byKey('cancelUpdate'));
      await tester.until(() => leftovers().isEmpty, 'the file to be deleted');
      expect(started, isEmpty);
      expect(closed, 0);

      await tester.pumpAndSettle();
      begin(tester);
      await tester.until(() => find.text('web').evaluate().isNotEmpty, 'the question');
      await tester.tap(byKey('closeAndUpdate'));
      await tester.until(() => closed == 1, 'the app to close');
      expect(started, hasLength(1));
    });

    for (final (how, cancel) in <(String, Future<void> Function(WidgetTester))>[
      ('Cancel', (tester) => tester.tap(byKey('cancelUpdate'))),
      ('Back', (tester) => tester.binding.handlePopRoute()),
      (
        'the lock of the vault',
        (tester) async => Navigator.of(tester.element(find.byType(Scaffold))).popUntil((route) => route.isFirst),
      ),
    ]) {
      testWidgets('does not start when the download ends while $how closes the dialog', (tester) async {
        await show(tester);
        final slow = _LateInstaller(
          folder: () async => dir,
          client: releases,
          launch: (program, arguments) async => started.add((program, arguments)),
        );
        begin(tester, using: slow);
        await tester.until(() => slow.downloaded, 'the download');
        await cancel(tester);
        await tester.pump();
        expect(find.byType(AlertDialog), findsOneWidget, reason: 'it is still closing');
        slow.arrives.complete();
        await tester.pump();
        await tester.until(() => closed == 1 || leftovers().isEmpty, 'the end of the update');
        await tester.pumpAndSettle();
        expect(started, isEmpty);
        expect(closed, 0);
        expect(leftovers(), isEmpty);
      });
    }

    testWidgets('says when the file is not the published one, and can be tried again', (tester) async {
      await show(tester);
      final published = releases.file;
      releases.file = [...published]..[0] ^= 1;
      begin(tester);
      await tester.until(() => byKey('updateProblem').evaluate().isNotEmpty, 'the problem');
      expect(find.textContaining('not the one the project published'), findsOneWidget);
      expect(started, isEmpty);
      expect(leftovers(), isEmpty);
      releases.file = published;
      await tester.tap(byKey('retryUpdate'));
      await tester.until(() => closed == 1, 'the app to close');
    });

    testWidgets('does not start the installer when the work cannot be saved, and can be tried again', (tester) async {
      await show(tester);
      saves = false;
      begin(tester);
      await tester.until(() => byKey('updateProblem').evaluate().isNotEmpty, 'the problem');
      expect(find.textContaining('Check that there is free space'), findsOneWidget);
      expect(started, isEmpty);
      expect(closed, 0);
      await tester.until(() => leftovers().isEmpty, 'the file to be deleted');
      saves = true;
      await tester.tap(byKey('retryUpdate'));
      await tester.until(() => closed == 1, 'the app to close');
      expect(started, hasLength(1));
    });

    testWidgets('leaves the app open when Windows does not start the installer', (tester) async {
      await show(tester);
      starts = false;
      begin(tester);
      await tester.until(() => byKey('updateProblem').evaluate().isNotEmpty, 'the problem');
      expect(find.textContaining('did not start the installer'), findsOneWidget);
      expect(closed, 0);
      expect(leftovers(), isEmpty);
    });
  });

  testWidgets('the installed app is updated from About, after it names the open connections', (tester) async {
    final updates = UpdateChecker(version: '1.3.0', releaseBuild: false, client: releases, installer: installer());
    final app = await Shell.start(tester, updates: updates);
    await app.tap('host-alpha');
    await app.until(() => app.connector.opened['alpha.test'] != null, 'the connection');
    app.connector.last('alpha.test').send('router> ');
    await app.settle();
    await app.tap('nav-settings');
    await tester.drag(app.key('settings-general'), const Offset(0, -400));
    await app.settle();
    await app.tap('settings-about');
    await app.tap('checkForUpdates');
    await app.until(() => app.shows('updateNow'), 'the update');
    expect(app.shows('openReleases'), isFalse);
    await tester.tap(app.key('updateNow'));
    await app.until(() => app.shows('closeAndUpdate'), 'the question');
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('alpha')), findsOneWidget);
    await tester.tap(app.key('cancelUpdate'));
    await app.settle();
    expect(started, isEmpty);
  });
}
