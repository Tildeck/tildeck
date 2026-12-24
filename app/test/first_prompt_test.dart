import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'forward_manager_test.dart' show UnreachableConnector;
import 'shell_harness.dart';
import 'test_secrets.dart';

void main() {
  testWidgets('the saved username is one tap away at a Telnet login prompt', (tester) async {
    final shell = await Shell.start(
      tester,
      hosts: const [
        HostEntry(id: 'sw', name: 'sw', host: 'sw.test', username: 'ops', protocol: ConnectionProtocol.telnet),
      ],
    );
    await shell.tap('host-sw');
    final server = shell.connector.last('sw.test');
    expect(shell.shows('fillUsername'), isFalse);
    server.send('login: ');
    await shell.settle();
    expect(find.text('Sign in as ops'), findsOneWidget);
    await shell.tap('fillUsername');
    expect(server.typed, 'ops\r');
    expect(shell.shows('fillUsername'), isFalse);
  });

  testWidgets('the system of a new host is not asked for when that is turned off', (tester) async {
    final shell = await Shell.start(
      tester,
      hosts: [
        for (final name in ['one', 'two'])
          HostEntry(id: name, name: name, host: '$name.test', username: 'ops', password: testSecret()),
      ],
      connector: UnreachableConnector(),
    );
    bool asks() => tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.onOsDetected != null;
    await shell.tap('host-one');
    expect(asks(), isTrue);
    await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(detectSystem: false)));
    await shell.tap('nav-hosts');
    await shell.tap('host-two');
    expect(asks(), isFalse);
  });
}
