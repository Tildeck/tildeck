import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'shell_harness.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];

void main() {
  final skip = host == null && env['TILDECK_REQUIRE_SSH_TESTS'] == null;

  Future<Shell> connect(WidgetTester tester, {required Size size, bool keyBar = false}) async {
    if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
    final shell = await Shell.start(
      tester,
      size: size,
      keyBar: keyBar,
      connector: SshConnector(knownHosts: MemoryKnownHosts()),
      hosts: [
        HostEntry(
          id: 'server',
          name: 'Web 01',
          host: host!,
          port: int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222,
          username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
          password: env['TILDECK_TEST_SSH_PASSWORD'],
          os: HostOs.alpine,
        ),
      ],
    );
    await shell.tap('host-server');
    await shell.until(() => shell.shows('trustHostKey'), 'the question about the server');
    await shell.tap('trustHostKey');
    return shell;
  }

  Iterable<TerminalPanel> panels(WidgetTester tester) =>
      tester.widgetList<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false));

  Future<void> leave(WidgetTester tester, Shell shell) async {
    final clients = [for (final panel in panels(tester)) panel.session.client].nonNulls;
    await tester.pumpWidget(const SizedBox());
    await shell.until(() => clients.every((client) => client.isClosed), 'the connections to close');
    await shell.settle();
  }

  Future<void> findSshd(WidgetTester tester, Shell shell) async {
    await tester.enterText(shell.key('searchProcesses'), 'sshd');
    final row = find.descendant(of: find.byType(ListTile), matching: find.textContaining('sshd'));
    await shell.until(() => row.evaluate().isNotEmpty, 'the processes');
  }

  testWidgets('the numbers under the terminal open the panel beside it, and the setting removes both', (tester) async {
    final shell = await connect(tester, size: const Size(1280, 800));
    await shell.until(() => shell.shows('usageSummary'), 'the numbers');
    await shell.tap('usageSummary');
    await findSshd(tester, shell);
    expect(shell.shows('cpuGraph'), isTrue);
    await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(serverUsage: false)));
    await shell.settle();
    expect(shell.shows('usageSummary'), isFalse);
    expect(shell.shows('cpuGraph'), isFalse);
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('on a phone the usage opens from the menu of the terminal', (tester) async {
    final shell = await connect(tester, size: const Size(412, 915), keyBar: true);
    await shell.until(
      () => tester.widgetList<TerminalPanel>(find.byType(TerminalPanel)).any((panel) => panel.session.usage != null),
      'the readings',
    );
    await shell.tap('sessionMenu');
    await shell.tap('openUsage');
    await findSshd(tester, shell);
    expect(shell.shows('cpuGraph'), isTrue);
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('a container opens its log and a terminal beside the first, on one connection', (tester) async {
    final shell = await connect(tester, size: const Size(1280, 900));
    await shell.until(() => shell.shows('usageSummary'), 'the numbers');
    final server = panels(tester).single.session;
    await shell.tap('usageSummary');
    await tester.tap(find.text('Containers'));
    await shell.until(() => shell.shows('container-web'), 'the containers');
    await shell.tap('containerActions-web');
    await shell.tap('containerLogs');
    TerminalSession? inContainer() =>
        panels(tester).map((panel) => panel.session).where((session) => session.container != null).firstOrNull;
    await shell.until(() => inContainer()?.state == SessionState.connected, 'the log');
    final logs = inContainer()!;
    expect(logs.displayName, 'web logs');
    await shell.until(() => logs.terminal.buffer.getText().contains('a line of the log'), 'a line of the log');
    expect(shell.shows('container-web'), isTrue, reason: 'the list stays beside it');
    expect(server.client!.isClosed, isFalse);

    await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(autocomplete: true)));
    await shell.settle();
    expect((logs.autocomplete, logs.isSsh), (false, false));
    await tester.tap(find.byKey(const ValueKey('tab-1')), buttons: kSecondaryMouseButton);
    await shell.settle();
    expect(shell.shows('tabRename'), isTrue);
    expect(shell.shows('tabDuplicate'), isFalse);
    expect(shell.shows('tabFiles'), isFalse);
    await tester.tapAt(const Offset(640, 880));
    await shell.settle();

    logs.disconnect();
    await shell.settle();
    await shell.tap('reconnectNow');
    await shell.until(() => logs.state == SessionState.connected, 'the log again');
    expect(panels(tester).map((panel) => panel.session), contains(server));
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('a folder of the scan opens in the files of the server, also from a container', (tester) async {
    final shell = await connect(tester, size: const Size(1280, 900));
    await shell.until(() => shell.shows('usageSummary'), 'the numbers');
    final client = panels(tester).single.session.client!;
    Future<String> run(String command) async {
      String? answer;
      client.run(command).then((output) => answer = utf8.decode(output).trim()).ignore();
      await shell.until(() => answer != null, command);
      return answer!;
    }

    final large = await run('mktemp -d /tmp/large-XXXXXX');
    await run('fallocate -l 300M $large/file');
    await shell.tap('usageSummary');
    await shell.until(() => shell.shows('disk-/'), 'the disks');
    await shell.tap('disk-/');
    await shell.until(() => shell.shows('diskItem-/tmp'), 'the scan');

    Future<void> openFiles(String path) async {
      await tester.tap(find.descendant(of: find.byKey(ValueKey('diskItem-$path')), matching: find.byType(IconButton)));
      await shell.until(() {
        final files = tester.widgetList<FilesPage>(find.byType(FilesPage)).toList();
        return files.length == 1 && files.single.browser.path == path;
      }, 'the files in $path');
    }

    await openFiles('/tmp');
    await shell.tap('tab-0');
    await shell.tap('diskItem-/tmp');
    await openFiles(large);

    await shell.tap('tab-0');
    expect(shell.shows('diskItem-$large'), isTrue, reason: 'the scan stays where it was');
    await shell.tap('scanBack');
    await shell.tap('scanBack');
    await tester.tap(find.text('Containers'));
    await shell.until(() => shell.shows('container-web'), 'the containers');
    await shell.tap('containerActions-web');
    await shell.tap('containerTerminal');
    await shell.until(
      () => panels(
        tester,
      ).any((panel) => panel.session.container != null && panel.session.state == SessionState.connected),
      'the terminal inside',
    );
    await shell.tap('disk-/');
    await openFiles('/tmp');
    expect(find.byType(FilesPage, skipOffstage: false), findsOneWidget);

    await shell.tap('filesSource');
    await shell.tap('source-local');
    await shell.until(() => !shell.shows('serverPane'), 'this computer on both sides');
    await shell.tap('tab-0');
    await openFiles('/tmp');
    expect(find.byType(FilesPage, skipOffstage: false), findsNWidgets(2));
    expect(shell.shows('serverPane'), isTrue);
    await run('rm -rf $large');
    await leave(tester, shell);
  }, skip: skip);

  testWidgets('on a phone a container opens over the sheet it was chosen in', (tester) async {
    final shell = await connect(tester, size: const Size(412, 915), keyBar: true);
    await shell.until(() => panels(tester).any((panel) => panel.session.containers != null), 'the readings');
    await shell.tap('sessionMenu');
    await shell.tap('openUsage');
    await tester.tap(find.text('Containers'));
    await shell.until(() => shell.shows('container-web'), 'the containers');
    await shell.tap('containerActions-web');
    await shell.tap('containerTerminal');
    await shell.until(
      () => panels(
        tester,
      ).any((panel) => panel.session.container != null && panel.session.state == SessionState.connected),
      'the terminal inside',
    );
    expect(find.byType(BottomSheet), findsNothing);
    await leave(tester, shell);
  }, skip: skip);
}
