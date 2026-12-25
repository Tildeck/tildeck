import 'dart:io';

import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'shell_harness.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_SSH_HOST'];

void main() {
  final skip = _host == null
      ? (_env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  testWidgets(
    'a saved workspace opens its terminals in their folders, with the command that ran typed and not run',
    skip: skip != null,
    (tester) async {
      final shell = await Shell.start(
        tester,
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        hosts: [
          HostEntry(
            id: 'server',
            name: 'Server',
            host: _host!,
            port: int.parse(_env['TILDECK_TEST_SSH_PORT'] ?? '2222'),
            username: _env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
            password: _env['TILDECK_TEST_SSH_PASSWORD'],
          ),
        ],
      );
      List<TerminalPanel> panels() =>
          tester.widgetList<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false)).toList();
      String text(TerminalPanel panel) => panel.session.terminal.buffer.getText();

      await shell.tap('host-server');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => text(panels().single).trim().isNotEmpty, 'the prompt');
      await shell.tap('nav-hosts');
      await shell.tap('host-server');
      await shell.until(() => panels().length == 2 && text(panels().last).trim().isNotEmpty, 'the second terminal');
      await shell.tap('splitView');

      final first = panels().first.session;
      first.run('mkdir -p "/tmp/my site" && cd "/tmp/my site"');
      await shell.until(() => first.commands.isNotEmpty && first.runningCommand == null, 'the new folder');
      first.run('sleep 600');
      await shell.until(() => first.runningCommand == 'sleep 600', 'the running command');
      await shell.tap('saveWorkspace');
      await tester.enterText(shell.key('workspaceName'), 'Work');
      await shell.tap('saveWorkspaceConfirm');
      await shell.until(() => shell.vault.workspaces.isNotEmpty, 'the saved workspace');
      final saved = shell.vault.workspaces.single;
      final at = saved.commands.indexOf('sleep 600');
      expect(saved.folders[at], '/tmp/my site');
      expect(saved.commands[1 - at], isNull);

      await shell.tap('nav-hosts');
      await shell.tap('workspace-${saved.id}');
      await shell.until(
        () => panels().length == 4 && panels().skip(2).any((p) => text(p).contains('sleep 600')),
        'the reopened terminals',
      );
      final again = panels().skip(2).firstWhere((p) => text(p).contains('sleep 600')).session;
      String? folder;
      await shell.until(() {
        again.findFolder().then((found) => folder = found);
        return folder != null;
      }, 'the folder');
      expect(folder, '/tmp/my site');
      expect(again.commandLine.text, 'sleep 600');
      expect(again.runningCommand, isNull);
      await tester.pumpWidget(const SizedBox());
      await shell.settle();
    },
  );
}
