import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'fake_relay.dart' show useRealSockets;
import 'shell_harness.dart';
import 'test_secrets.dart';
import 'waits.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_SSH_HOST'];
final _port = _env['TILDECK_TEST_SSH_PORT'] ?? '2222';
final _user = _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';

void main() {
  final skip = _host == null
      ? (_env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  Future<void> files(Shell shell, bool Function() opened) async {
    await shell.until(() => shell.shows('trustHostKey') || opened(), 'the host key question or the files');
    if (shell.shows('trustHostKey')) await shell.tester.tap(shell.key('trustHostKey'));
    await shell.until(opened, 'the files');
  }

  testWidgets(
    'files are opened without a terminal, for an address that is not saved and for a host',
    skip: skip != null,
    (tester) async {
      useRealSockets();
      final shell = await Shell.start(
        tester,
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        entries: const [
          RelayEntry(id: 'other', name: 'Other site', agentId: 'agent-other'),
          GroupEntry(id: 'site', name: 'Site'),
        ],
        hosts: [
          HostEntry(
            id: 'server',
            name: 'Server',
            group: 'Site',
            host: _host!,
            port: int.parse(_port),
            username: _user,
            password: _env['TILDECK_TEST_SSH_PASSWORD'],
          ),
        ],
      );
      await shell.tap('quickConnect');
      await tester.enterText(shell.key('host'), '$_user@$_host:$_port');
      await tester.enterText(shell.key('password'), _env['TILDECK_TEST_SSH_PASSWORD'] ?? '');
      await shell.tap('connectFiles');
      await files(shell, () => shell.vault.history.length == 1);
      expect(find.byType(FilesPage), findsOneWidget);
      expect(find.byType(TerminalPanel), findsNothing);
      var entry = shell.vault.history.single;
      expect((entry.files, entry.hostId, entry.endedAt), (true, null, null));
      await shell.settle();
      await tester.tap(shell.key('tab-0'), buttons: 4);
      await shell.until(() => shell.vault.history.single.endedAt != null, 'the end in the history');
      expect(shell.vault.history.single.failed, isFalse);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await shell.settle();
      await shell.tap('paletteItem-0');
      await files(shell, () => shell.vault.history.length == 2);
      entry = shell.vault.history.first;
      expect((entry.files, entry.hostId), (true, 'server'));
      expect(find.byType(TerminalPanel), findsNothing);

      await tester.untilDone(() async {
        await shell.vault.put(const GroupEntry(id: 'site', name: 'Site', proxyId: 'other'));
        await shell.vault.setAccount(
          SyncAccount(
            server: 'http://127.0.0.1:1',
            email: 'dana@example.com',
            deviceId: 'device',
            deviceName: 'Laptop',
            token: testSecret(),
          ),
        );
      }, 'the change of the host');
      final browser = tester.widget<FilesPage>(find.byType(FilesPage)).browser;
      final forEditor = await tester.resultOf(browser.terminalTarget!);
      expect((forEditor!.host, forEditor.site), (_host, null), reason: 'the files are still those of the first server');
      await tester.tap(shell.key('tab-0'), buttons: kSecondaryButton);
      await shell.settle();
      await shell.tap('tabTerminal');
      await shell.until(() => find.byType(TerminalPanel).evaluate().isNotEmpty, 'the terminal');
      final beside = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
      expect((beside.target.host, beside.target.site), (_host, null));
      await shell.until(() => beside.state == SessionState.connected, 'the connection of the terminal');
      await shell.tap('tab-0');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await shell.settle();
      await shell.tap('paletteItem-1');
      await shell.until(() => shell.shows('filesRetry'), 'the agent that does not answer');
      expect(find.textContaining('· Other site'), findsWidgets);
      await tester.untilDone(
        () => shell.vault.put(const GroupEntry(id: 'site', name: 'Site')),
        'the group without the agent',
      );
      await shell.tap('filesRetry');
      await files(shell, () => shell.vault.history.length == 4);
      await shell.settle();
      expect(find.textContaining('· Other site'), findsNothing);
      expect(shell.vault.history.first.agentId, isNull);
      await tester.pumpWidget(const SizedBox());
      await shell.settle();
    },
  );
}
