import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/platform/device_key_chips.dart';
import 'package:tildeck/platform/security_keys.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/updates.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'log_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

class FakeConnection implements SSHSocket {
  final _incoming = StreamController<Uint8List>();
  final _outgoing = StreamController<List<int>>();
  final _done = Completer<void>();
  final _typed = <int>[];

  FakeConnection() {
    _outgoing.stream.listen(_typed.addAll);
  }

  String get typed => utf8.decode(_typed.where((byte) => byte < 0x80 && byte >= 0x0a).toList());
  bool get closed => _done.isCompleted;
  void send(String text) => _incoming.add(utf8.encode(text));
  void hangUp() => unawaited(_incoming.close());

  @override
  Stream<Uint8List> get stream => _incoming.stream;

  @override
  StreamSink<List<int>> get sink => _outgoing.sink;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> close() async => destroy();

  @override
  void destroy() {
    if (!closed) _done.complete();
  }

  @override
  Future<void> flush() async {}
}

class FakeConnector extends SshConnector {
  FakeConnector({KnownHosts? knownHosts}) : super(knownHosts: knownHosts ?? MemoryKnownHosts());

  final opened = <String, List<FakeConnection>>{};
  Completer<void>? gate;

  FakeConnection last(String host) => opened[host]!.last;

  @override
  Future<SSHSocket> openSocket(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
  }) async {
    await gate?.future;
    final connection = FakeConnection();
    opened.putIfAbsent(target.host, () => []).add(connection);
    return connection;
  }
}

HostEntry telnetHost(String name) =>
    HostEntry(id: name, name: name, host: '$name.test', port: 23, username: '', protocol: ConnectionProtocol.telnet);

class Shell {
  Shell(this.tester, this.vault, this.secret, this.connector, this.settings, this.logs);

  final WidgetTester tester;
  final PersonalVault vault;
  final String secret;
  final FakeConnector connector;
  final DeviceSettingsStore settings;
  final SessionLogs? logs;

  static Future<Shell> start(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    List<HostEntry>? hosts,
    List<PortForwardEntry> rules = const [],
    List<VaultEntry> entries = const [],
    String locale = 'en',
    ThemeMode mode = ThemeMode.light,
    SshConnector? connector,
    bool keyBar = false,
    UpdateChecker? updates,
    Directory? logFolder,
    SessionLogs Function(PersonalVault vault)? logsOf,
    Future<void> Function(SessionLogs logs)? withLogs,
    DeviceSettings device = const DeviceSettings(),
    DeviceKeyChips? deviceKeyChips,
    SecurityKeys? securityKeys,
    bool? ownTitleBar,
    ({PersonalVault vault, String password})? opened,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final secret = opened?.password ?? testSecret();
    final vault =
        opened?.vault ??
        (await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('tildeck-shell');
          addTearDown(() => dir.delete(recursive: true));
          final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
          await v.load();
          await v.create(secret);
          for (final host in hosts ?? [telnetHost('alpha'), telnetHost('beta'), telnetHost('gamma')]) {
            await v.put(host);
          }
          for (final entry in [...rules, ...entries]) {
            await v.put(entry);
          }
          return v;
        }))!;
    final logs = await tester.runAsync(() async {
      if (logFolder == null) return logsOf?.call(vault);
      final logs = logsIn(logFolder, vault);
      await withLogs?.call(logs);
      return logs;
    });
    final fake = FakeConnector();
    final settings = DeviceSettingsStore(
      initial: device.copyWith(locale: () => Locale(locale), themeMode: mode),
    );
    await tester.pumpWidget(
      TildeckApp(
        vault: vault,
        commonPasswords: CommonPasswords({}),
        checker: ServerChecker(),
        connector: connector ?? fake,
        showKeyBar: keyBar,
        settings: settings,
        updates: updates,
        logs: logs,
        deviceKeyChips: deviceKeyChips,
        securityKeys: securityKeys,
        ownTitleBar: ownTitleBar,
      ),
    );
    final shell = Shell(tester, vault, secret, fake, settings, logs);
    await shell.settle();
    return shell;
  }

  Finder key(String name) => find.byKey(ValueKey(name));

  String terminalText(String host) => tester
      .widgetList<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false))
      .firstWhere((panel) => panel.session.target.host == '$host.test')
      .session
      .terminal
      .buffer
      .getText();

  bool shows(String name) => key(name).evaluate().isNotEmpty;

  Future<void> settle([int rounds = 12]) async {
    if (vault.status == VaultStatus.unlocked) await tester.untilSaved(vault);
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  Future<void> until(bool Function() done, String what) async {
    for (var i = 0; i < 600; i++) {
      if (done()) return;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 25));
    }
    final texts = tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).nonNulls;
    fail('timed out waiting for $what; on the screen: ${texts.join(' | ')}');
  }

  Future<void> tap(String name) async {
    await tester.ensureVisible(key(name));
    await tester.pump();
    await tester.tap(key(name));
    await settle();
  }

  Future<void> openFromMenu(String page) async {
    await tap('openMenu');
    await tap('nav-$page');
  }

  Future<void> back() async {
    await tester.binding.handlePopRoute();
    await settle();
  }

  Future<void> resize(Size size) async {
    tester.view.physicalSize = size;
    await settle();
  }

  Future<void> lock() async {
    vault.lock();
    await settle();
  }

  Future<void> unlock() async {
    await tester.runAsync(() => vault.unlock(secret));
    await settle();
  }
}
