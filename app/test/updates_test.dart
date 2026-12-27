import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/about_settings.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/updates.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

void main() {
  late Directory dir;
  late List<http.Request> requests;
  late DateTime now;
  String latest = 'v1.4.0';
  var online = true;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-updates');
    requests = [];
    now = DateTime.utc(2026, 10, 5, 9);
    latest = 'v1.4.0';
    online = true;
  });
  tearDown(() => dir.delete(recursive: true));

  UpdateChecker checker(String version) => UpdateChecker(
    version: version,
    releaseBuild: true,
    clock: () => now,
    resolveFile: () async => File('${dir.path}/updates.json'),
    client: MockClient((request) async {
      requests.add(request);
      if (!online) throw const SocketException('offline');
      return http.Response(jsonEncode({'tag_name': latest}), 200);
    }),
  );

  test('versions are compared by number, and a release is newer than its previews', () {
    expect(isNewerVersion('1.10.0', '1.9.3'), isTrue);
    expect(isNewerVersion('v2.0.0', '1.9.3'), isTrue);
    expect(isNewerVersion('1.9.3', '1.9.3'), isFalse);
    expect(isNewerVersion('1.9.2', '1.9.3'), isFalse);
    expect(isNewerVersion('1.0.0', '1.0.0-beta.2'), isTrue);
    expect(isNewerVersion('1.0.0-beta.2', '1.0.0'), isFalse);
    expect(isNewerVersion('nightly', '1.0.0'), isFalse);
  });

  test('a check asks only for the latest release and sends nothing about this device', () async {
    final updates = checker('1.3.0');
    await updates.check();
    expect((updates.state, updates.available), (UpdateState.available, '1.4.0'));
    final request = requests.single;
    expect('${request.url}', 'https://api.github.com/repos/Tildeck/tildeck/releases/latest');
    expect(request.method, 'GET');
    expect(request.body, isEmpty);
    expect(request.headers.keys.map((k) => k.toLowerCase()).toSet(), {'accept', 'user-agent'});
    expect(request.headers['User-Agent'], 'Tildeck');
  });

  test('the regular check runs at most once a day, across restarts, and fails silently', () async {
    expect(await checker('1.4.0').checkIfDue(), isFalse);
    now = now.add(const Duration(hours: 23));
    expect(await checker('1.3.0').checkIfDue(), isFalse);
    expect(requests, hasLength(1));

    now = now.add(const Duration(hours: 2));
    online = false;
    final offline = checker('1.3.0');
    expect(await offline.checkIfDue(), isFalse);
    expect(offline.state, UpdateState.idle);

    now = now.add(const Duration(days: 1, minutes: 1));
    online = true;
    expect(await checker('1.3.0').checkIfDue(), isTrue);
    expect(requests, hasLength(3));
  });

  testWidgets('the version comes with the app', (tester) async {
    final version = await tester.runAsync(() => UpdateChecker.versionOf(rootBundle));
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: $version+'));
  });

  testWidgets('About shows the version, finds an update, and opens its page', (tester) async {
    tester.view.physicalSize = const Size(420, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    final draft = SettingsDraft(vault, DeviceSettingsStore());
    final updates = UpdateChecker(
      version: '1.3.0',
      releaseBuild: true,
      client: MockClient((_) async => http.Response(jsonEncode({'tag_name': latest}), 200)),
    );
    final opened = <Uri>[];
    var opens = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (context, child) => UpdateScope(updates: updates, child: child!),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: draft,
            builder: (_, _) => SingleChildScrollView(
              child: AboutSettings(
                draft: draft,
                openLink: (uri) async {
                  opened.add(uri);
                  return opens;
                },
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Version 1.3.0'), findsOneWidget);
    bool automatic() => tester.widget<SwitchListTile>(find.byKey(const ValueKey('checkUpdates'))).value;
    expect(automatic(), isTrue, reason: 'on in a build from a release');
    await tester.tap(find.byKey(const ValueKey('checkUpdates')));
    await tester.pump();
    expect(automatic(), isFalse);
    expect(draft.dirty, isTrue, reason: 'saved with the other settings');

    await tester.tap(find.byKey(const ValueKey('checkForUpdates')));
    await tester.pumpAndSettle();
    expect(find.text('Tildeck 1.4.0 is available.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('openReleases')));
    await tester.pump();
    expect(opened, [releasesPage]);

    opens = false;
    await tester.tap(find.byKey(const ValueKey('openProject')));
    await tester.pumpAndSettle();
    expect(find.textContaining('$projectPage'), findsOneWidget, reason: 'the address, when no browser opened');
  });
}
