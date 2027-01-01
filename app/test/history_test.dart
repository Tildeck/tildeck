import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/history_recorder.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/session_logs.dart';
import 'package:tildeck/ui/history_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'hosts_support.dart' hide newVault;
import 'log_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

late Directory dir;

Future<PersonalVault> newVault() async {
  final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
  await vault.load();
  await vault.create(testSecret());
  return vault;
}

/// Moves a session to [state], as its connection would.
void moveTo(TerminalSession session, SessionState state, {ConnectProblem? problem}) {
  session
    ..state = state
    ..problem = problem
    // Any change notifies; renaming to nothing changes nothing else.
    ..rename(null);
}

void main() {
  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-history'));
  tearDown(() => dir.delete(recursive: true));

  test('a session is logged when it connects and closed off when it ends', () async {
    final vault = await newVault();
    var clock = DateTime.utc(2026, 10, 1, 9);
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops', hostId: 'h1'));
    recordHistory(vault, session, now: () => clock);

    moveTo(session, SessionState.connected);
    await vault.flush();
    expect(vault.history.single.endedAt, isNull);
    expect(vault.history.single.hostId, 'h1');

    clock = clock.add(const Duration(minutes: 42));
    moveTo(session, SessionState.closed);
    await vault.flush();
    final entry = vault.history.single;
    expect(entry.endedAt!.difference(entry.startedAt), const Duration(minutes: 42));
    expect(entry.failed, isFalse);
    expect(entry.label, 'ops@web.example.com');
  });

  test('a host that moves to another vault during a session keeps the connection in its history', () async {
    final vault = await newVault();
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops', hostId: 'h1'));
    recordHistory(vault, session);
    moveTo(session, SessionState.connected);
    await vault.flush();
    vault.hostsMoved({'h1': 'team/h2'});
    moveTo(session, SessionState.closed);
    await vault.flush();
    expect(vault.history.single.hostId, 'team/h2');
  });

  testWidgets('a connection that was opened for files opens them again', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.runAsync(
      () => vault.put(
        ConnectionLogEntry(
          id: 'l',
          hostId: 'web',
          label: 'ops@web.example.com',
          startedAt: DateTime.utc(2026, 10, 1, 9),
          files: true,
        ),
      ),
    );
    final opened = <String>[];
    await tester.pumpWidget(
      localized(
        HistoryPage(
          vault: vault,
          onReconnect: (_) => opened.add('terminal'),
          onFiles: (place) => opened.add('files of ${place.host.id}'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapKey('history-0');
    expect(opened, ['files of web']);
  });

  testWidgets('a connection that was not saved is opened again or saved, and the history is cleared with a way back', (
    tester,
  ) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    final at = DateTime.utc(2026, 10, 1, 9);
    await tester.runAsync(
      () => vault.putAll([
        for (final (i, hostId, label, protocol) in [
          (0, 'web', 'ops@web.example.com', ConnectionProtocol.ssh),
          (1, null, 'root@10.0.0.7:2222', ConnectionProtocol.ssh),
          (2, null, 'root@10.0.0.8', null),
          (3, null, '[2001:db8::7]:2323', ConnectionProtocol.telnet),
          (4, null, 'COM3', ConnectionProtocol.serial),
        ])
          ConnectionLogEntry(
            id: 'l$i',
            hostId: hostId,
            label: label,
            protocol: protocol,
            startedAt: at.subtract(Duration(hours: i)),
          ),
      ]),
    );
    final opened = <HostEntry>[];
    tester.window(phoneScreen);
    await tester.pumpWidget(localized(HistoryPage(vault: vault, onReconnect: (place) => opened.add(place.host))));
    await tester.pumpAndSettle();
    expect(find.text('root@10.0.0.7:2222'), findsOneWidget, reason: 'the address is written once');
    for (var i = 0; i < 5; i++) {
      await tester.tapKey('history-$i');
    }
    expect(
      [for (final host in opened) (host.username, host.host, host.port, host.protocol)],
      [
        ('ops', 'web.example.com', 22, ConnectionProtocol.ssh),
        ('root', '10.0.0.7', 2222, ConnectionProtocol.ssh),
        ('root', '10.0.0.8', 22, ConnectionProtocol.ssh),
        ('', '2001:db8::7', 2323, ConnectionProtocol.telnet),
      ],
    );

    expect(byKey('saveHistory-0'), findsNothing, reason: 'it is a saved host');
    await tester.tapKey('saveHistory-1');
    expect(find.widgetWithText(TextField, '10.0.0.7'), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tapKey('discardDraft');

    await tester.tapKey('clearHistory');
    expect(vault.history, isEmpty);
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(vault.history, hasLength(5));
  });

  testWidgets('the history is searched by name, address, and device, and a line opens its log', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web', name: 'Shop front')]);
    final at = DateTime(2026, 10, 1, 9);
    final logs = (await tester.runAsync(() async {
      final (logs, _) = await newLogs(vault: vault);
      await saveLog(logs, 'ops@web.example.com', at, 'uptime\n 09:00 up 12 days\n', connection: 'l0');
      await vault.putAll([
        for (final (i, hostId, label, device) in [
          (0, 'web', 'ops@web.example.com', 'Office PC'),
          (1, null, 'root@10.0.0.7', 'Pixel 9'),
        ])
          ConnectionLogEntry(
            id: 'l$i',
            hostId: hostId,
            label: label,
            device: device,
            startedAt: at.add(Duration(seconds: 2 - i)).toUtc(),
          ),
      ]);
      return logs;
    }))!;
    final settings = DeviceSettingsStore();
    tester.window(phoneScreen);
    await tester.pumpWidget(localized(HistoryPage(vault: vault, onReconnect: (_) {}, logs: logs, settings: settings)));
    await tester.until(() => byKey('historyLog-0').evaluate().isNotEmpty, 'the logs');
    expect(byKey('historyLog-1'), findsNothing);
    for (final (query, found) in [
      ('shop', [0]),
      ('10.0.0', [1]),
      ('pixel', [1]),
      ('OPS office', [0]),
      ('nothing', <int>[]),
    ]) {
      await tester.type('searchHistory', query);
      expect(
        [
          for (final i in [0, 1])
            if (byKey('history-$i').evaluate().isNotEmpty) i,
        ],
        found,
        reason: query,
      );
    }
    expect(find.text('No matches'), findsOneWidget);
    await tester.type('searchHistory', 'shop');
    await tester.tap(byKey('historyLog-0'));
    await tester.until(() => byKey('logText').evaluate().isNotEmpty, 'the log');
    expect(find.text('Shop front'), findsWidgets);
  });

  test('two sessions to one address in the same second lead to their own logs, also after a reconnection', () async {
    final vault = await newVault();
    final (logs, _) = await newLogs(vault: vault);
    final at = DateTime(2026, 10, 1, 9);
    var clock = at.add(const Duration(seconds: 1));
    const target = ConnectionTarget(host: 'web.example.com', username: 'ops');
    final sessions = [TerminalSession(target), TerminalSession(target)];
    for (final (i, session) in sessions.indexed) {
      final log = session.log = await logs.start(label: target.label, at: at);
      log.add('session $i');
      recordHistory(vault, session, now: () => clock);
      moveTo(session, SessionState.connected);
    }
    clock = clock.add(const Duration(seconds: 1));
    moveTo(sessions.last, SessionState.closed, problem: ConnectProblem.disconnected);
    moveTo(sessions.last, SessionState.connected);
    for (final session in sessions) {
      await session.log!.close();
    }
    final elsewhere = ConnectionLogEntry(id: 'elsewhere', label: target.label, startedAt: clock.toUtc());
    await vault.put(elsewhere);

    final saved = await logs.saved();
    final owners = LogOwners(vault);
    Future<String?> textOf(ConnectionLogEntry entry) async => switch (owners.logOf(entry, saved)) {
      final log? => (await logs.read(log)).text,
      null => null,
    };
    final here = [
      for (final entry in vault.history)
        if (entry.id != elsewhere.id) await textOf(entry),
    ];
    expect(here..sort(), ['session 0', 'session 1', 'session 1']);
    expect(await textOf(elsewhere), isNull, reason: 'another device wrote it');
  });

  test('a connection that never opened is logged as failed', () async {
    final vault = await newVault();
    final session = TerminalSession(const ConnectionTarget(host: 'down.example.com', username: 'ops'));
    recordHistory(vault, session);
    moveTo(session, SessionState.closed, problem: ConnectProblem.unreachable);
    await vault.flush();
    expect(vault.history.single.failed, isTrue);
  });

  test('a connection of an erased vault is not written into the next one', () async {
    final vault = await newVault();
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops'));
    recordHistory(vault, session);
    moveTo(session, SessionState.connected);
    await vault.flush();
    vault.lock();
    moveTo(session, SessionState.closed, problem: ConnectProblem.disconnected);
    moveTo(session, SessionState.connected);
    await vault.erase();
    moveTo(session, SessionState.closed);
    await vault.create(testSecret());
    await vault.flush();
    expect(vault.history, isEmpty);
  });

  test('the history keeps the newest connections up to its limit', () async {
    final vault = await newVault();
    final start = DateTime.utc(2026, 1, 1);
    for (var i = 0; i < PersonalVault.historyLimit + 3; i++) {
      await vault.logConnection(
        ConnectionLogEntry(
          id: vault.newId(),
          label: 'c$i',
          startedAt: start.add(Duration(minutes: i)),
        ),
      );
    }
    final history = vault.history;
    expect(history, hasLength(PersonalVault.historyLimit));
    expect(history.first.label, 'c${PersonalVault.historyLimit + 2}', reason: 'newest first');
    expect(history.last.label, 'c3', reason: 'the three oldest are gone');
    // Hundreds of encrypted saves: slow on a loaded machine.
  }, timeout: const Timeout(Duration(minutes: 3)));
}
