import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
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

  Future<void> leave(WidgetTester tester, Shell shell) async {
    await tester.pumpWidget(const SizedBox());
    await shell.settle();
  }

  testWidgets('the numbers under the terminal open the panel beside it, and the setting removes both', (tester) async {
    final shell = await connect(tester, size: const Size(1280, 800));
    await shell.until(() => shell.shows('usageSummary'), 'the numbers');
    await shell.tap('usageSummary');
    await shell.until(() => find.textContaining('sshd').evaluate().isNotEmpty, 'the processes');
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
    await shell.until(() => find.textContaining('sshd').evaluate().isNotEmpty, 'the processes');
    expect(shell.shows('cpuGraph'), isTrue);
    await leave(tester, shell);
  }, skip: skip);
}
