// Golden images of the client's screens in English LTR and Hebrew RTL, light
// and dark, rendered with the bundled fonts. They are the reviewable
// screenshots of the app: test/goldens/*.png.
//
// Regenerate after an intended visual change, inside the Flutter toolchain
// container only (fonts render differently elsewhere):
//   flutter test --update-goldens test/golden_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/files/line_ends.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/ssh/containers.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/file_browser.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/proxy.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/relay_agents.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/sync/recovery_key.dart';
import 'package:tildeck/terminal/pane_tree.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/connect_form.dart';
import 'package:tildeck/ui/file_editor_page.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/group_editor_page.dart';
import 'package:tildeck/ui/history_page.dart';
import 'package:tildeck/ui/logs_page.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/key_bar_editor.dart';
import 'package:tildeck/ui/keys_page.dart';
import 'package:tildeck/ui/known_hosts_page.dart';
import 'package:tildeck/ui/host_key_dialog.dart';
import 'package:tildeck/ui/password_pages.dart';
import 'package:tildeck/ui/phone_look.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/ui/relay_agents_page.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/ui/settings_page.dart';
import 'package:tildeck/ui/account_page.dart';
import 'package:tildeck/ui/delete_account_page.dart';
import 'package:tildeck/ui/sync_status.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/ui/terminal_side_panel.dart';
import 'package:tildeck/vault/command_store.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';
import 'package:xterm/xterm.dart' show TerminalView;

import 'connect_support.dart';
import 'fake_certificates.dart';
import 'fake_files.dart';
import 'fake_sync_server.dart';
import 'fake_usage.dart';
import 'log_support.dart';
import 'own_vault_support.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';
import 'waits.dart';

Future<void> loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      loader.addFont(File(file).readAsBytes().then(ByteData.sublistView));
    }
    await loader.load();
  }

  await load('Heebo', [
    for (final w in ['Regular', 'Medium', 'Bold', 'ExtraBold']) 'assets/fonts/Heebo-$w.ttf',
  ]);
  await load('JetBrainsMono', [
    for (final w in ['Regular', 'Bold']) 'assets/fonts/jetbrains-mono/JetBrainsMono-$w.ttf',
  ]);
  await load('SymbolsNerdFontMono', ['assets/fonts/nerd-symbols/SymbolsNerdFontMono-Regular.ttf']);

  // Material icons ship with the SDK; tests otherwise draw them as boxes.
  final sdk =
      Platform.environment['FLUTTER_ROOT'] ?? File(Platform.resolvedExecutable).parent.parent.parent.parent.path;
  final icons = File('$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) await load('MaterialIcons', [icons.path]);
}

/// A common Android phone: 412x915 logical pixels.
void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

/// A laptop screen: 1280x800 logical pixels, the desktop layout.
void desktop(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

final onWindows = TargetPlatformVariant.only(TargetPlatform.windows);

Widget screen(String locale, ThemeMode mode, Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildTheme(Brightness.light),
  darkTheme: buildTheme(Brightness.dark),
  themeMode: mode,
  locale: Locale(locale),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  builder: (_, child) => PhoneLook(child: child!),
  home: child,
);

final readyServer = MockClient((request) async {
  final body = request.url.path == '/api/info'
      ? {'name': 'tildeck', 'version': '0.1.0', 'protocol_version': kProtocolVersion}
      : {'status': 'ok', 'database': 'ok', 'error': null};
  return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
});

const sampleTarget = ConnectionTarget(host: 'prod-web-01.example.com', username: 'deploy');

TerminalSession sampleSession() => showSample(TerminalSession(sampleTarget));

T showSample<T extends TerminalSession>(T session) {
  session.state = SessionState.connected;
  session.terminal.write(
    'Welcome to Ubuntu 26.04 LTS (GNU/Linux 6.14.0-15-generic x86_64)\r\n\r\n'
    '\x1b[1;32mdeploy@prod-web-01\x1b[0m:\x1b[1;34m~\x1b[0m\$ systemctl status nginx --no-pager\r\n'
    '\x1b[1;32m\u25cf\x1b[0m nginx.service - A high performance web server\r\n'
    '     Loaded: loaded (/usr/lib/systemd/system/nginx.service; enabled)\r\n'
    '     Active: \x1b[1;32mactive (running)\x1b[0m since Tue 2026-09-29 08:12:44 UTC\r\n'
    '   Main PID: 1204 (nginx)\r\n\r\n'
    '\x1b[1;32mdeploy@prod-web-01\x1b[0m:\x1b[1;34m~\x1b[0m\$ ',
  );
  return session;
}

/// A certificate for deploy and root, valid until the start of 2030.
final sampleCertificate = certificateFor(
  'ssh-ed25519 ${base64.encode([0, 0, 0, 11, ...'ssh-ed25519'.codeUnits, 0, 0, 0, 32, ...List.filled(32, 1)])}',
  principals: ['deploy', 'root'],
  before: 1893456000,
);

/// The recovery key the recovery screens show in these images. Deliberately
/// invalid display data: the app's decoder refuses it (its padding bits are
/// not zero), so it is no one's recovery key and opens nothing. A test below
/// keeps it that way.
const sampleRecoveryKey = 'K7QD-2M9X-VH4T-8RWC-ZP3N-6YJB-F1GE-5SAK-0T8M-QW2D-HX7C-9VNR-4BJP-E6F';

/// The master password of [sampleVault], new for each run.
final sampleMasterPassword = testSecret();

Future<PersonalVault> sampleVault({required bool unlocked}) async {
  final dir = await Directory.systemTemp.createTemp('tildeck-golden');
  final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
  await vault.load();
  await vault.create(sampleMasterPassword);
  final key = KeyEntry(id: 'k1', name: 'Laptop Ed25519', privateKey: testSecret());
  await vault.put(key);
  for (final h in const [
    HostEntry(
      id: 'h1',
      name: 'Web 01',
      group: 'Production',
      host: 'prod-web-01.example.com',
      username: 'deploy',
      auth: HostAuth.key,
      keyId: 'k1',
      tags: ['nginx', 'eu-west'],
      os: HostOs.ubuntu,
    ),
    HostEntry(
      id: 'h2',
      name: 'Database',
      group: 'Production',
      host: 'db.internal.example.com',
      port: 2222,
      username: 'postgres',
      jumpHostId: 'h1',
      os: HostOs.debian,
    ),
    HostEntry(
      id: 'h3',
      name: 'Home server',
      group: 'Home',
      host: '192.168.1.20',
      username: 'shlomi',
      os: HostOs.alpine,
      tint: HostTint.amber,
    ),
    HostEntry(id: 'h4', name: 'Build box', host: 'ci.example.com', username: 'runner'),
  ]) {
    await vault.put(h);
  }
  if (!unlocked) vault.lock();
  return vault;
}

Widget app(PersonalVault vault, String locale, ThemeMode mode) => TildeckApp(
  vault: vault,
  commonPasswords: CommonPasswords({'1q2w3e4r5t6y'}),
  checker: ServerChecker(client: readyServer),
  connector: SshConnector(knownHosts: MemoryKnownHosts()),
  showKeyBar: false,
  initialLocale: Locale(locale),
  initialThemeMode: mode,
);

FakeLocalStore sampleComputer() => FakeLocalStore()
  ..homeFolder = '/home/shlomi/Projects'
  ..addFolder('/home/shlomi/Projects/site')
  ..addFile('/home/shlomi/Projects/nginx.conf', '', size: 2210);

FakeServerBrowser sampleFiles() => FakeServerBrowser(
  FakeServer()
    ..homeFolder = '/home/deploy/releases'
    ..free = (free: 48318382080, total: 107374182400)
    ..addFolder('/home/deploy/releases/current', link: true)
    ..addFolder('/home/deploy/releases/v1.4.2')
    ..addFile('/home/deploy/releases/deploy.log', '', size: 48213)
    ..addFile('/home/deploy/releases/app-v1.4.2.tar.gz', '', size: 18874368),
);

TransferCenter sampleTransfers() {
  final here = sampleComputer();
  final server = FakeServer();
  Transfer sample(String name, TransferDirection direction, int size, String into) => Transfer(
    name: name,
    direction: direction,
    from: direction == TransferDirection.upload ? here : server,
    to: direction == TransferDirection.upload ? server : here,
    folder: '/',
    entry: RemoteEntry(name: name, path: '/$name', isDirectory: false, isLink: false, size: size),
    toLabel: into,
    total: size,
  );
  return TransferCenter()
    ..transfers.addAll([
      sample('app-v1.4.3.tar.gz', TransferDirection.upload, 20000000, 'deploy@prod-web-01.example.com')
        ..show(state: TransferState.running, done: 13000000),
      sample('deploy.log', TransferDirection.download, 48213, '/home/shlomi/Downloads')
        ..show(state: TransferState.done, done: 48213),
    ]);
}

Widget samplePage({required bool phone}) => FilesPage(
  browser: sampleFiles(),
  title: 'deploy@prod-web-01.example.com',
  settings: DeviceSettingsStore(),
  platform: FakeFilesPlatform(phone: phone),
  center: sampleTransfers(),
  localBrowser: phone ? null : FakeLocalBrowser(sampleComputer()),
);

SyncServices syncServices(PersonalVault vault, FakeSyncServer server) {
  final engine = SyncEngine(
    vault: vault,
    serverFor: (address) => SyncServer(address, client: server.client),
    changeDelay: const Duration(days: 1),
    interval: const Duration(days: 1),
  );
  return SyncServices(
    vault: vault,
    engine: engine,
    accounts: AccountService(vault: vault, engine: engine),
    checker: ServerChecker(client: server.client),
    commonPasswords: CommonPasswords({'1q2w3e4r5t6y'}),
  );
}

/// Lets asset loading and the first frames finish.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pumpAndSettle();
  }
}

void main() {
  setUpAll(loadFonts);

  test('the sample recovery key is not a valid recovery key', () async {
    expect(RecoveryKeyCodec(await VaultCrypto.load()).decode(sampleRecoveryKey), isNull);
  });

  for (final locale in ['en', 'he']) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('hosts $locale ${mode.name}', (tester) async {
        phone(tester);
        final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
        await tester.pumpWidget(app(vault, locale, mode));
        await settle(tester);
        final dir = tester.widget<Directionality>(find.byType(Directionality).first).textDirection;
        expect(dir, locale == 'he' ? TextDirection.rtl : TextDirection.ltr);
        await expectLater(find.byType(TildeckApp), matchesGoldenFile('goldens/hosts_${locale}_${mode.name}.png'));
      });

      testWidgets('quick connect form $locale ${mode.name}', (tester) async {
        phone(tester);
        final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
        await tester.pumpWidget(
          screen(
            locale,
            mode,
            Scaffold(
              body: ConnectForm(vault: vault, onConnect: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('host')), sampleTarget.host);
        await tester.enterText(find.byKey(const ValueKey('username')), sampleTarget.username);
        await tester.pumpAndSettle();
        // Hosts and usernames stay LTR in both languages.
        expect(
          tester
              .widget<EditableText>(
                find.descendant(of: find.byKey(const ValueKey('host')), matching: find.byType(EditableText)),
              )
              .textDirection,
          TextDirection.ltr,
        );
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/connect_${locale}_${mode.name}.png'));
      });
    }
  }

  for (final (locale, mode, name) in [
    ('en', ThemeMode.light, 'welcome'),
    ('he', ThemeMode.dark, 'welcome'),
    ('en', ThemeMode.light, 'create'),
    ('he', ThemeMode.dark, 'create'),
    ('en', ThemeMode.dark, 'unlock'),
    ('he', ThemeMode.light, 'unlock'),
  ]) {
    testWidgets('$name vault $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        if (name == 'unlock') return sampleVault(unlocked: false);
        final v = PersonalVault(
          crypto: VaultCrypto.load(),
          resolveFile: () async => File('${Directory.systemTemp.createTempSync('tildeck-golden').path}/vault.json'),
        );
        await v.load();
        return v;
      }))!;
      await tester.pumpWidget(app(vault, locale, mode));
      await settle(tester);
      if (name == 'create') {
        await tester.tap(find.byKey(const ValueKey('startHere')));
        await tester.pumpAndSettle();
      }
      await expectLater(find.byType(TildeckApp), matchesGoldenFile('goldens/${name}_vault_${locale}_${mode.name}.png'));
    });
  }

  for (final (locale, mode) in [('en', ThemeMode.light), ('he', ThemeMode.dark)]) {
    testWidgets('terminal with key bar $locale ${mode.name}', (tester) async {
      phone(tester);
      final session = sampleSession();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: TerminalPanel(session: session, showKeyBar: true, onReconnect: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The terminal is LTR even inside a Hebrew interface.
      expect(Directionality.of(tester.element(find.byType(TerminalView))), TextDirection.ltr);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/terminal_${locale}_${mode.name}.png'));
    });

    testWidgets('keypad and key bar editor $locale ${mode.name}', (tester) async {
      phone(tester);
      final session = sampleSession();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: TerminalPanel(session: session, showKeyBar: true, onReconnect: () {}),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('keypadToggle')));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/keypad_${locale}_${mode.name}.png'));

      final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
      final draft = SettingsDraft(vault, DeviceSettingsStore());
      addTearDown(draft.dispose);
      await tester.pumpWidget(screen(locale, mode, KeyBarEditorPage(draft: draft)));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/key_bar_${locale}_${mode.name}.png'));
    });

    testWidgets('changed host key $locale ${mode.name}', (tester) async {
      phone(tester);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          const Scaffold(
            body: HostKeyDialog(
              target: sampleTarget,
              status: HostKeyStatus.changed,
              previous: KnownHost(
                type: 'ssh-ed25519',
                fingerprint: 'SHA256:3kDbQ0yq8pZs1m8o5kqf2m5bN7r0A9dEo6wQz1cX4sY',
              ),
              presented: KnownHost(
                type: 'ssh-ed25519',
                fingerprint: 'SHA256:Vt9QwLr2bH6cN1xZs0pK4yF8mE3uJ7aG5dR2oW9nT1k',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/host_key_changed_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('connecting to a server $locale ${mode.name}', (tester) async {
      phone(tester);
      final server = FakeSyncServer();
      final services = (await tester.runAsync(() async => syncServices(await sampleVault(unlocked: true), server)))!;
      await tester.pumpWidget(screen(locale, mode, AccountPage(services: services)));
      await tester.pumpAndSettle();
      Future<void> matches(String name) =>
          expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/${name}_${locale}_${mode.name}.png'));
      await matches('connect_address');
      await chooseOnServer(tester, 'chooseSignIn', address: 'https://sync.example.com');
      await tester.enterText(find.byKey(const ValueKey('syncEmail')), 'dana@example.com');
      await tester.pumpAndSettle();
      await matches('connect_sign_in');
      await tester.tap(find.byKey(const ValueKey('connectBack')));
      await tester.pumpAndSettle();
      await matches('connect_account');
    });

    testWidgets('recovery key $locale ${mode.name}', (tester) async {
      phone(tester);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
              child: RecoveryKeyView(recoveryKey: sampleRecoveryKey, onDone: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/recovery_key_${locale}_${mode.name}.png'));
    });

    testWidgets('sync signed in $locale ${mode.name}', (tester) async {
      phone(tester);
      final server = FakeSyncServer();
      server
        ..account = {'email': 'shlomi@example.com'}
        ..devices['me'] = {'id': 'me', 'name': 'Office PC', 'status': 'active', 'token': server.tokenA}
        ..devices['laptop'] = {'id': 'laptop', 'name': 'Travel laptop', 'status': 'active', 'token': testSecret()}
        ..devices['phone'] = {'id': 'phone', 'name': 'Pixel 9', 'status': 'pending', 'token': testSecret()};
      final services = (await tester.runAsync(() async {
        final vault = await sampleVault(unlocked: true);
        await vault.setAccount(
          SyncAccount(
            server: 'https://sync.example.com',
            email: 'shlomi@example.com',
            deviceId: 'me',
            deviceName: 'Office PC',
            token: server.tokenA,
          ),
        );
        return syncServices(vault, server);
      }))!;
      services.engine.lastSynced = DateTime.utc(2026, 9, 30, 14, 5);
      await tester.pumpWidget(screen(locale, mode, AccountPage(services: services)));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('approve-phone')), findsOneWidget);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/sync_signed_in_${locale}_${mode.name}.png'),
      );
      await tester.tap(find.byKey(const ValueKey('approve-phone')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/approve_device_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('relay agents $locale ${mode.name}', (tester) async {
      phone(tester);
      final server = FakeSyncServer()
        ..relays.addAll([
          for (final (id, name, online, seen) in [
            ('office', 'Office', true, '2026-09-30T14:05:00Z'),
            ('home', 'Home', false, '2026-09-29T21:40:00Z'),
          ])
            {'id': id, 'name': name, 'created_at': '2026-09-01T09:00:00Z', 'last_seen_at': seen, 'online': online},
        ]);
      server.devices['me'] = {'id': 'me', 'name': 'Office PC', 'status': 'active', 'token': server.tokenA};
      final vault = (await tester.runAsync(() async {
        final vault = await sampleVault(unlocked: true);
        await vault.putAll(const [
          RelayEntry(id: 'relay-office', name: 'Office', agentId: 'office'),
          RelayEntry(id: 'relay-home', name: 'Home', agentId: 'home'),
        ]);
        await vault.setAccount(
          SyncAccount(
            server: 'https://sync.example.com',
            email: 'shlomi@example.com',
            deviceId: 'me',
            deviceName: 'Office PC',
            token: server.tokenA,
          ),
        );
        return vault;
      }))!;
      RelayAgents.of(vault).serverFor = (address) => SyncServer(address, client: server.client);
      await tester.pumpWidget(screen(locale, mode, RelayAgentsPage(vault: vault)));
      await tester.until(() => find.byKey(const ValueKey('relay-home')).evaluate().isNotEmpty, 'the agents');
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/relay_agents_${locale}_${mode.name}.png'));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('delete the account $locale ${mode.name}', (tester) async {
      phone(tester);
      final services = (await tester.runAsync(() async {
        final vault = await sampleVault(unlocked: true);
        final account = SyncAccount(
          server: 'https://sync.example.com',
          email: 'shlomi@example.com',
          deviceId: 'me',
          deviceName: 'Office PC',
          token: testSecret(),
        );
        await vault.setAccount(account);
        return syncServices(vault, FakeSyncServer());
      }))!;
      await tester.pumpWidget(screen(locale, mode, DeleteAccountPage(services: services, days: 7)));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/delete_account_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('recover and change password $locale ${mode.name}', (tester) async {
      phone(tester);
      final services = (await tester.runAsync(
        () async => syncServices(await sampleVault(unlocked: true), FakeSyncServer()),
      ))!;
      await tester.pumpWidget(screen(locale, mode, RecoveryPage(services: services)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('recoverAddress')), 'https://sync.example.com');
      await tester.enterText(find.byKey(const ValueKey('recoverEmail')), 'shlomi@example.com');
      await tester.enterText(find.byKey(const ValueKey('recoverKey')), sampleRecoveryKey);
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/recover_${locale}_${mode.name}.png'));

      await tester.pumpWidget(screen(locale, mode, ChangePasswordPage(services: services)));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/change_password_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('files $locale ${mode.name}', (tester) async {
      phone(tester);
      await tester.pumpWidget(screen(locale, mode, samplePage(phone: true)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/files_${locale}_${mode.name}.png'));
    });

    testWidgets('desktop files $locale ${mode.name}', (tester) async {
      desktop(tester);
      await tester.pumpWidget(screen(locale, mode, samplePage(phone: false)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('row-app-v1.4.2.tar.gz')));
      await tester.pump(const Duration(milliseconds: 100));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/desktop_files_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('snippets $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        await v.put(const SnippetEntry(id: 's1', name: 'Restart web', command: 'sudo systemctl restart nginx'));
        await v.put(const SnippetEntry(id: 's2', name: 'Disk usage', command: 'df -h\ndu -sh /var/log/*'));
        await v.put(const SnippetEntry(id: 's3', name: 'Tail app log', command: 'tail -f /var/log/app/current.log'));
        return v;
      }))!;
      await tester.pumpWidget(screen(locale, mode, SnippetsPage(vault: vault)));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/snippets_${locale}_${mode.name}.png'));
    });

    testWidgets('group settings $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        await v.put(
          const GroupEntry(
            id: 'g1',
            name: 'Production',
            username: 'deploy',
            keyId: 'k1',
            env: {'LANG': 'en_US.UTF-8'},
            proxyId: 'p1',
          ),
        );
        await v.put(
          ProxyEntry(
            id: 'p1',
            name: 'Office proxy',
            kind: ProxyKind.http,
            host: 'proxy.office.example.com',
            port: 3128,
            username: 'shlomi',
            // One character, as the image shows it masked: one dot.
            password: testSecretLetter(),
          ),
        );
        return v;
      }))!;
      await tester.pumpWidget(screen(locale, mode, GroupEditorPage(vault: vault, name: 'Production')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/group_settings_${locale}_${mode.name}.png'),
      );

      // The chosen proxy, open for editing.
      await tester.tap(find.byKey(const ValueKey('editProxy')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('deleteProxy')), findsOneWidget);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/proxy_editor_${locale}_${mode.name}.png'));
    });

    testWidgets('file editor $locale ${mode.name}', (tester) async {
      phone(tester);
      final file = EditedFile(
        path: '/etc/nginx/sites-available/app.conf',
        text:
            'server {\n    listen 80;\n    server_name app.example.com;\n\n    location / {\n'
            '        proxy_pass http://127.0.0.1:3000;\n    }\n}\n',
        lineEnds: LineEnds.of(''),
      );
      await tester.pumpWidget(screen(locale, mode, FileEditorPage(browser: sampleFiles(), file: file)));
      await tester.pumpAndSettle();
      tester.state<FileEditorPageState>(find.byType(FileEditorPage)).text.text = '${file.text}# edited\n';
      for (var i = 0; i < 4; i++) {
        await settle(tester);
        await tester.pump(const Duration(milliseconds: 300));
      }
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/file_editor_${locale}_${mode.name}.png'));
    });

    testWidgets('known hosts $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        final known = VaultKnownHosts(v);
        await known.trustOwn(
          'prod-web-01.example.com',
          22,
          const KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:3kDbQ0yq8pZs1m8o5kqf2m5bN7r0A9dEo6wQz1cX4sY'),
        );
        await known.trustOwn(
          'db.internal.example.com',
          2222,
          const KnownHost(
            type: 'ecdsa-sha2-nistp256',
            fingerprint: 'SHA256:Vt9QwLr2bH6cN1xZs0pK4yF8mE3uJ7aG5dR2oW9nT1k',
          ),
        );
        return v;
      }))!;
      await tester.pumpWidget(screen(locale, mode, KnownHostsPage(vault: vault)));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/known_hosts_${locale}_${mode.name}.png'));
    });

    testWidgets('desktop hosts $locale ${mode.name}', (tester) async {
      desktop(tester);
      final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
      await tester.pumpWidget(app(vault, locale, mode));
      await settle(tester);
      expect(find.byKey(const ValueKey('nav-hosts')), findsOneWidget, reason: 'the sidebar');
      expect(find.byKey(const ValueKey('placeHosts')), findsNothing, reason: 'the sidebar takes its place');
      await expectLater(find.byType(TildeckApp), matchesGoldenFile('goldens/desktop_hosts_${locale}_${mode.name}.png'));

      // A host opens for editing in a panel beside the grid.
      await tester.tap(find.byKey(const ValueKey('hostMenu-h1')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hostEdit')));
      await settle(tester);
      await expectLater(
        find.byType(TildeckApp),
        matchesGoldenFile('goldens/desktop_host_panel_${locale}_${mode.name}.png'),
      );
      await tester.tap(find.byKey(const ValueKey('closePanel')));
      await settle(tester);

      // Another section opens in place, with no page over the sidebar.
      await tester.tap(find.byKey(const ValueKey('nav-keys')));
      await settle(tester);
      expect(find.byKey(const ValueKey('nav-hosts')), findsOneWidget);
      await expectLater(find.byType(TildeckApp), matchesGoldenFile('goldens/desktop_keys_${locale}_${mode.name}.png'));
    });

    testWidgets('keys $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        await v.put(
          KeyEntry(
            id: 'k1',
            name: 'Laptop Ed25519',
            privateKey: testSecret(),
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:3kDbQ0yq8pZs1m8o5kqf2m5bN7r0A9dEo6wQz1cX4sY',
            publicKey: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ laptop',
            certificate: sampleCertificate,
          ),
        );
        await v.put(
          KeyEntry(
            id: 'k2',
            name: 'Old servers',
            privateKey: testSecret(),
            keyType: 'ssh-rsa',
            fingerprint: 'SHA256:Vt9QwLr2bH6cN1xZs0pK4yF8mE3uJ7aG5dR2oW9nT1k',
            publicKey: 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQ old',
          ),
        );
        return v;
      }))!;
      await tester.pumpWidget(screen(locale, mode, KeysPage(vault: vault)));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/keys_${locale}_${mode.name}.png'));
    });

    testWidgets('telnet host $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
      const router = HostEntry(
        id: 't1',
        name: 'Core switch',
        group: 'Network',
        host: '10.0.0.2',
        port: 23,
        username: 'admin',
        protocol: ConnectionProtocol.telnet,
      );
      await tester.pumpWidget(screen(locale, mode, HostEditorPage(vault: vault, host: router)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agentForwarding')), findsNothing, reason: 'SSH only');
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/telnet_host_${locale}_${mode.name}.png'));
    });

    testWidgets('serial host $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
      const console = HostEntry(
        id: 's1',
        name: 'Lab router console',
        group: 'Network',
        host: 'COM3',
        port: 9600,
        username: '',
        protocol: ConnectionProtocol.serial,
      );
      await tester.pumpWidget(screen(locale, mode, HostEditorPage(vault: vault, host: console)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('jumpHost')), findsNothing, reason: 'a local port');
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/serial_host_${locale}_${mode.name}.png'));
    });

    testWidgets('settings on the desktop $locale ${mode.name}', (tester) async {
      desktop(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        await v.put(v.preferences.copyWith(terminalTheme: 'solarized-dark', fontSize: 15));
        return v;
      }))!;
      final page = SettingsPage(
        vault: vault,
        settings: DeviceSettingsStore(),
        sync: syncServices(vault, FakeSyncServer()),
        initial: SettingsCategory.terminalLook,
      );
      await tester.pumpWidget(screen(locale, mode, page));
      await tester.pumpAndSettle();
      // An unsaved change shows the save bar.
      await tester.ensureVisible(find.byKey(const ValueKey('theme-dracula')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('theme-dracula')));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/settings_${locale}_${mode.name}.png'));
    });

    testWidgets('security settings on a phone $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
      final page = SettingsPage(
        vault: vault,
        settings: DeviceSettingsStore(),
        sync: syncServices(vault, FakeSyncServer()),
        mobileOptions: true,
      );
      await tester.pumpWidget(screen(locale, mode, page));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-security')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_security_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('identities $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        await v.put(IdentityEntry(id: 'i1', name: 'Deploy', username: 'deploy', keyId: v.keys.first.id));
        await v.put(IdentityEntry(id: 'i2', name: 'Admin', username: 'admin', password: testSecret()));
        await v.put(const IdentityEntry(id: 'i3', name: 'Backup', username: 'backup'));
        return v;
      }))!;
      await tester.pumpWidget(screen(locale, mode, IdentitiesPage(vault: vault)));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/identities_${locale}_${mode.name}.png'));
    });

    testWidgets('terminal search $locale ${mode.name}', (tester) async {
      phone(tester);
      final session = sampleSession();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: TerminalPanel(session: session, showKeyBar: false, onReconnect: () {}),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('terminalSearch')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('terminalSearchField')), 'nginx');
      await tester.pump();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/terminal_search_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('new connection $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final vault = await sampleVault(unlocked: true);
        for (final (hostId, label) in [(vault.hosts.first.id, vault.hosts.first.label), (null, 'admin@192.168.1.1')]) {
          await vault.put(
            ConnectionLogEntry(
              id: vault.newId(),
              hostId: hostId,
              label: label,
              device: 'Phone',
              startedAt: DateTime.utc(2026, 1, 1),
              protocol: ConnectionProtocol.ssh,
            ),
          );
        }
        return vault;
      }))!;
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: ConnectForm(vault: vault, recentOf: vault, onConnect: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/new_connection_${locale}_${mode.name}.png'),
      );
    });

    testWidgets('states of the sync $locale ${mode.name}', (tester) async {
      phone(tester);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  for (final (on, quiet) in [
                    (context.colors.desk, context.colors.deskMuted),
                    (context.colors.page, context.colors.muted),
                  ])
                    ColoredBox(
                      color: on,
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (final state in SyncState.values) SyncStateIcon(state, size: 40, on: on, quiet: quiet),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/sync_states_${locale}_${mode.name}.png'));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('server usage beside the terminal $locale ${mode.name}', (tester) async {
      desktop(tester);
      final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
      final usage = FakeUsage();
      final monitor = ServerMonitor(usage, isShown: () => true);
      final session = showSample(UsageSession(sampleTarget)..os = HostOs.ubuntu)
        ..monitor = monitor
        ..docker = ContainerMonitor(
          open: () async => FakeUsage(),
          run: (_) async => throw StateError('no server'),
          isShown: () => true,
        );
      addTearDown(session.dispose);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: TerminalPanel(session: session, showKeyBar: false, onReconnect: () {}),
                ),
                SizedBox(
                  width: DeviceSettings.usualSidePanelWidth,
                  child: TerminalSidePanel(
                    vault: vault,
                    store: CommandStore(vault),
                    session: session,
                    view: SidePanelView.usage,
                    onView: (_) {},
                    onSnippet: (_) {},
                    onContainer: (_, _) {},
                    onDatabase: (_) {},
                    onFiles: (_) {},
                    onClose: () {},
                    onResize: (_) {},
                    onResized: () {},
                    onUsualWidth: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(seconds: 3));
      }
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/server_usage_${locale}_${mode.name}.png'));
      await tester.tap(find.byKey(const ValueKey('disk-/')));
      await tester.pump();
      usage.scanning.add('seen 21810380');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/disk_scan_${locale}_${mode.name}.png'));
      usage.answerScan(isPartial: true);
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/disk_items_${locale}_${mode.name}.png'));
      await tester.tap(find.byKey(const ValueKey('scanBack')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(lookupAppLocalizations(Locale(locale)).portsTitle));
      await tester.pump(const Duration(milliseconds: 400));
      await monitor.openTunnel(monitor.ports![2]);
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/server_ports_${locale}_${mode.name}.png'));
      await tester.tap(find.text(lookupAppLocalizations(Locale(locale)).containersTitle));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('containerActions-traefik')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/server_containers_${locale}_${mode.name}.png'),
      );
      session.docker!.dispose();
      monitor.dispose();
      session.monitor = null;
    });

    testWidgets('history $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        final at = DateTime.utc(2026, 9, 30, 9);
        await v.put(
          ConnectionLogEntry(
            id: v.newId(),
            hostId: 'h1',
            label: 'deploy@prod-web-01.example.com',
            startedAt: at,
            endedAt: at.add(const Duration(hours: 1, minutes: 12)),
            device: 'Office PC',
          ),
        );
        await v.put(
          ConnectionLogEntry(
            id: v.newId(),
            hostId: 'h2',
            label: 'postgres@db.internal.example.com:2222',
            startedAt: at.add(const Duration(hours: 3)),
            endedAt: at.add(const Duration(hours: 3, minutes: 4)),
            device: 'Pixel 9',
          ),
        );
        await v.put(
          ConnectionLogEntry(
            id: v.newId(),
            label: 'root@10.0.0.7',
            startedAt: at.add(const Duration(hours: 5)),
            endedAt: at.add(const Duration(hours: 5, seconds: 3)),
            failed: true,
          ),
        );
        return v;
      }))!;
      await tester.pumpWidget(screen(locale, mode, HistoryPage(vault: vault, onReconnect: (_) {})));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/history_${locale}_${mode.name}.png'));
    });

    testWidgets('session logs $locale ${mode.name}', (tester) async {
      phone(tester);
      final (vault, logs) = (await tester.runAsync(() async {
        final vault = await sampleVault(unlocked: true);
        final (logs, _) = await newLogs(vault: vault);
        final at = DateTime(2026, 9, 30, 9);
        await saveLog(logs, 'deploy@prod-web-01.example.com', at, 'uptime\n' * 900, hostId: 'h1');
        await saveLog(
          logs,
          'postgres@db.internal.example.com:2222',
          at.add(const Duration(hours: 3)),
          'vacuum\n',
          hostId: 'h2',
        );
        await saveLog(logs, 'root@10.0.0.7', at.subtract(const Duration(days: 1)), 'reboot\n');
        await vault.put(
          logFromAnotherDevice(
            'there',
            'uptime\n' * 40,
            hostId: 'h2',
            label: 'postgres@db.internal.example.com:2222',
            at: at.add(const Duration(hours: 5)),
            note: (bookmarked: true, comment: 'Before the upgrade'),
          ),
        );
        return (vault, logs);
      }))!;
      await tester.pumpWidget(
        screen(locale, mode, LogsPage(logs: logs, vault: vault, settings: DeviceSettingsStore())),
      );
      await tester.until(() => find.byKey(const ValueKey('logsCount')).evaluate().isNotEmpty, 'the logs');
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/logs_${locale}_${mode.name}.png'));
    });

    testWidgets('waiting for approval $locale ${mode.name}', (tester) async {
      phone(tester);
      final server = FakeSyncServer()..shownApprovalCode = '123456';
      final password = sampleMasterPassword;
      final pending = (await tester.runAsync(() async {
        final first = syncServices(await sampleVault(unlocked: true), server);
        await first.accounts.register(
          address: 'https://sync.example.com',
          email: 'shlomi@example.com',
          password: password,
          recoveryKey: await first.accounts.newRecoveryKey(password),
          locale: 'en',
          deviceName: 'Office PC',
        );
        first.engine.dispose();
        final dir = await Directory.systemTemp.createTemp('tildeck-golden');
        final empty = PersonalVault(
          crypto: VaultCrypto.load(),
          resolveFile: () async => File('${dir.path}/vault.json'),
        );
        await empty.load();
        return syncServices(empty, server).accounts.signIn(
          address: 'https://sync.example.com',
          email: 'shlomi@example.com',
          password: password,
          deviceName: 'Pixel 9',
        );
      }))!;
      addTearDown(pending.abandon);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
              child: PendingDeviceView(pending: pending, onDone: () {}),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/sync_waiting_${locale}_${mode.name}.png'));
    });
  }

  for (final (locale, mode) in [('en', ThemeMode.light), ('he', ThemeMode.dark)]) {
    Future<PersonalVault> withRules() async {
      final vault = await sampleVault(unlocked: true);
      for (final rule in const [
        PortForwardEntry(
          id: 'f1',
          name: 'Postgres',
          hostId: 'h2',
          bindPort: 5433,
          destHost: 'localhost',
          destPort: 5432,
        ),
        PortForwardEntry(
          id: 'f2',
          name: 'Share my dev server',
          hostId: 'h1',
          kind: ForwardKind.remote,
          bindPort: 8080,
          destHost: '127.0.0.1',
          destPort: 3000,
        ),
        PortForwardEntry(id: 'f3', name: 'Browse from home', hostId: 'h3', kind: ForwardKind.dynamic, bindPort: 1080),
      ]) {
        await vault.put(rule);
      }
      return vault;
    }

    testWidgets('port forwarding $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(withRules))!;
      final manager = ForwardManager();
      addTearDown(manager.dispose);
      // A rule whose host could not be reached shows why.
      await tester.runAsync(
        () => manager.start(
          ownRule(
            vault.forwards.firstWhere((r) => r.id == 'f2'),
            ({required attended}) => throw const SocketException('down'),
          ),
        ),
      );
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          PortForwardsPage(
            vault: vault,
            settings: DeviceSettingsStore(),
            manager: manager,
            connect: (_, _) => throw UnimplementedError(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(manager.problemOf('f2'), ForwardProblem.connectFailed);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/forwards_${locale}_${mode.name}.png'));
    });

    testWidgets('port forwarding rule $locale ${mode.name}', (tester) async {
      phone(tester);
      final vault = (await tester.runAsync(withRules))!;
      final manager = ForwardManager();
      addTearDown(manager.dispose);
      await tester.pumpWidget(
        screen(
          locale,
          mode,
          PortForwardsPage(
            vault: vault,
            settings: DeviceSettingsStore(),
            manager: manager,
            connect: (_, _) => throw UnimplementedError(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('forwardMenu-Browse from home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('editForward')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/forward_editor_${locale}_${mode.name}.png'),
      );
    });
  }

  // The looks to choose from, on the main screen.
  for (final (palette, locale, mode) in [
    (ThemePalette.midnight, 'he', ThemeMode.dark),
    (ThemePalette.midnight, 'en', ThemeMode.light),
    (ThemePalette.daylight, 'he', ThemeMode.light),
    (ThemePalette.daylight, 'en', ThemeMode.dark),
  ]) {
    testWidgets(
      'desktop hosts in ${palette.name} $locale ${mode.name}',
      (tester) async {
        desktop(tester);
        final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
        await tester.pumpWidget(
          TildeckApp(
            vault: vault,
            commonPasswords: CommonPasswords({'1q2w3e4r5t6y'}),
            checker: ServerChecker(client: readyServer),
            connector: SshConnector(knownHosts: MemoryKnownHosts()),
            showKeyBar: false,
            settings: DeviceSettingsStore(
              initial: DeviceSettings(locale: Locale(locale), themeMode: mode, palette: palette),
            ),
          ),
        );
        await settle(tester);
        await expectLater(
          find.byType(TildeckApp),
          matchesGoldenFile('goldens/desktop_hosts_${palette.name}_${locale}_${mode.name}.png'),
        );
      },
      variant: palette == ThemePalette.midnight ? onWindows : const DefaultTestVariant(),
    );
  }

  for (final (locale, mode) in [('he', ThemeMode.dark), ('en', ThemeMode.light)]) {
    Future<Shell> midnight(WidgetTester tester, Size size) async {
      final shell = await Shell.start(
        tester,
        size: size,
        locale: locale,
        mode: mode,
        hosts: [
          telnetHost('web-01').copyWith(group: 'Production', tags: ['nginx', 'eu-west']),
          const HostEntry(
            id: 'web-02',
            name: 'web-02',
            group: 'Production',
            host: '10.0.0.5',
            username: 'deploy',
            os: HostOs.debian,
          ),
          const HostEntry(
            id: 'database',
            name: 'Database',
            group: 'Production',
            host: 'db.internal.example.com',
            port: 2222,
            username: 'postgres',
            os: HostOs.ubuntu,
          ),
          const HostEntry(
            id: 'router',
            name: 'router',
            group: 'Home',
            host: '192.168.1.1',
            username: 'admin',
            tint: HostTint.amber,
          ),
        ],
        device: const DeviceSettings(palette: ThemePalette.midnight),
      );
      await shell.tap('host-web-01');
      return shell;
    }

    testWidgets('desktop host editor beside a connected host in midnight $locale ${mode.name}', (tester) async {
      final shell = await midnight(tester, const Size(1280, 800));
      await shell.tap('nav-hosts');
      await shell.tap('hostMenu-database');
      await shell.tap('hostEdit');
      await settle(tester);
      await expectLater(
        find.byType(TildeckApp),
        matchesGoldenFile('goldens/desktop_editor_midnight_${locale}_${mode.name}.png'),
      );
    }, variant: onWindows);

    testWidgets('phone hosts in midnight $locale ${mode.name}', (tester) async {
      final shell = await midnight(tester, const Size(360, 740));
      await shell.tap('sessionBack');
      await tester.drag(shell.key('host-router'), const Offset(0, 400));
      await settle(tester);
      await expectLater(
        find.byType(TildeckApp),
        matchesGoldenFile('goldens/phone_hosts_midnight_${locale}_${mode.name}.png'),
      );
    });
  }

  testWidgets('the look is chosen in the general settings', (tester) async {
    desktop(tester);
    final vault = (await tester.runAsync(() => sampleVault(unlocked: true)))!;
    final store = DeviceSettingsStore();
    final page = SettingsPage(
      vault: vault,
      settings: store,
      sync: syncServices(vault, FakeSyncServer()),
      initial: SettingsCategory.general,
    );
    await tester.pumpWidget(screen('he', ThemeMode.light, page));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('palette-midnight')));
    await tester.tap(find.byKey(const ValueKey('palette-midnight')));
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/settings_look_he_light.png'));
  });

  // Sessions on the desktop: browser tabs, the bar beside them, and the
  // terminal's status line. Nothing listens on port 1, so both show their
  // dropped state and its banner.
  for (final (locale, mode) in [('en', ThemeMode.dark), ('he', ThemeMode.light)]) {
    testWidgets('desktop sessions $locale ${mode.name}', (tester) async {
      desktop(tester);
      final vault = (await tester.runAsync(() async {
        final v = await sampleVault(unlocked: true);
        for (final (id, name, os) in [('s1', 'Web 01', HostOs.ubuntu), ('s2', 'Database', HostOs.fedora)]) {
          await v.put(
            HostEntry(id: id, name: name, host: '127.0.0.1', port: 1, username: 'ops', password: testSecret(), os: os),
          );
        }
        return v;
      }))!;
      await tester.pumpWidget(app(vault, locale, mode));
      await settle(tester);
      for (final id in ['s1', 's2']) {
        await tester.tap(find.byKey(ValueKey('host-$id')));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('nav-hosts')));
        await settle(tester);
      }
      await tester.tap(find.byKey(const ValueKey('tab-0')));
      await settle(tester);
      await expectLater(
        find.byType(TildeckApp),
        matchesGoldenFile('goldens/desktop_sessions_${locale}_${mode.name}.png'),
      );
    });
  }

  for (final (palette, locale, mode) in [
    (ThemePalette.midnight, 'he', ThemeMode.dark),
    (ThemePalette.midnight, 'en', ThemeMode.light),
    (ThemePalette.tildeck, 'en', ThemeMode.dark),
  ]) {
    testWidgets('the window bar in ${palette.name} $locale ${mode.name}', (tester) async {
      final shell = await Shell.start(
        tester,
        locale: locale,
        mode: mode,
        device: DeviceSettings(palette: palette),
        ownTitleBar: true,
      );
      Future<void> matches(String name) => expectLater(
        find.byType(TildeckApp),
        matchesGoldenFile('goldens/window_bar_${name}_${palette.name}_${locale}_${mode.name}.png'),
      );
      await matches('hosts');
      await shell.tap('host-alpha');
      await shell.tap('nav-hosts');
      await shell.tap('host-beta');
      await matches('tabs');
      await shell.lock();
      await matches('locked');
    }, variant: onWindows);
  }

  for (final (locale, mode) in [('en', ThemeMode.light), ('he', ThemeMode.dark)]) {
    testWidgets('a workspace on the desktop $locale ${mode.name}', (tester) async {
      final names = {'web': 'Web 01', 'db': 'Database', 'cache': 'Cache', 'edge': 'Edge router'};
      final shell = await Shell.start(
        tester,
        locale: locale,
        mode: mode,
        hosts: [
          for (final (i, MapEntry(key: id, value: name)) in names.entries.indexed)
            HostEntry(
              id: id,
              name: name,
              host: '$id.example.com',
              port: 23,
              username: '',
              protocol: ConnectionProtocol.telnet,
              tint: HostTint.values[i],
            ),
        ],
      );
      shell.vault
          .put(
            WorkspaceEntry(
              id: 'w',
              name: 'Morning checks',
              hostIds: const ['web', 'db', 'cache'],
              layout: PaneNode.fromJson(const {
                'axis': 'row',
                'panes': [
                  0,
                  {
                    'axis': 'column',
                    'panes': [1, 2],
                    'shares': [0.4, 0.6],
                  },
                ],
                'shares': [0.55, 0.45],
              }),
            ),
          )
          .ignore();
      await shell.settle();
      await shell.tap('host-edge');
      await shell.tap('nav-hosts');
      await shell.tap('workspace-w');
      for (final id in names.keys) {
        shell.connector.last('$id.example.com').send('Welcome to $id\r\nops@$id:~\$ ');
      }
      shell.connector.last('web.example.com').send('\x1b]0;ops@web: ~/releases\x07');
      shell.connector.last('db.example.com').send('\r\nDo you want to continue? [Y/n] ');
      await shell.tap('broadcast');
      await shell.tap('paneReceives-2');
      await shell.settle(30);
      Future<void> look(String name) async =>
          expectLater(find.byType(TildeckApp), matchesGoldenFile('goldens/${name}_${locale}_${mode.name}.png'));
      await look('workspace_split');
      await shell.tap('splitView');
      await shell.settle(30);
      await look('workspace_focus');
      EditableText.debugDeterministicCursor = true;
      addTearDown(() => EditableText.debugDeterministicCursor = false);
      await shell.tap('openPalette');
      await shell.settle(30);
      await look('palette');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await shell.settle();
      await shell.tap('showShortcuts');
      await shell.settle(30);
      await look('settings_shortcuts');
    });

    testWidgets('open sessions on a phone $locale ${mode.name}', (tester) async {
      HostEntry device(String id, String name, HostTint? tint) => HostEntry(
        id: id,
        name: name,
        host: '$id.example.com',
        port: 23,
        username: '',
        protocol: ConnectionProtocol.telnet,
        tint: tint,
      );
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        locale: locale,
        mode: mode,
        keyBar: true,
        hosts: [
          device('core', 'Core switch, second floor', HostTint.amber),
          device('edge', 'Edge router', null),
          device('lab', 'Lab switch', HostTint.pink),
        ],
      );
      for (final id in ['core', 'edge', 'lab']) {
        await shell.tap('host-$id');
        shell.connector.last('$id.example.com').send('Welcome to $id\r\n$id> ');
        await shell.settle();
        if (id != 'lab') await shell.tap('sessionBack');
      }
      shell.connector.last('core.example.com').send('\r\nPassword: ');
      shell.connector.last('edge.example.com').send('show version\r\n');
      shell.connector.last('lab.example.com').hangUp();
      await shell.settle(30);
      Future<void> look(String name) async =>
          expectLater(find.byType(TildeckApp), matchesGoldenFile('goldens/phone_${name}_${locale}_${mode.name}.png'));
      await look('session');
      await shell.tap('sessionBack');
      await shell.tap('placeConnections');
      await shell.settle(30);
      await look('connections');
      await shell.tap('placeSettings');
      await shell.settle(30);
      await look('settings');
      await shell.tap('placeHosts');
      await shell.tap('hostMenu-core');
      await shell.settle(30);
      await look('host_menu');
      await shell.back();
      await shell.tap('openMenu');
      await shell.settle(30);
      await look('menu');
    });
  }
}
