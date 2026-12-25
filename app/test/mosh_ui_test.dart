import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/mosh/start.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/connect_host.dart';
import 'package:tildeck/ui/host_editor_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

const moshTarget = ConnectionTarget(host: 'web.example.com', username: 'ops', mosh: true);

class SilentSession extends TerminalSession {
  SilentSession(super.target, this._silence);
  final Duration? _silence;

  @override
  Duration? get silence => _silence;
}

void main() {
  test('a host saved before Mosh opens as it was, and one with Mosh is still SSH to an older version', () {
    const plain = HostEntry(id: 'h', name: 'Web', host: 'web.example.com', username: 'ops');
    final old = {...plain.dataJson()}
      ..remove('own_mosh')
      ..remove('mosh_command');
    expect(HostEntry.fromJson('h', old).mosh, isNull);

    const mosh = HostEntry(
      id: 'h',
      name: 'Web',
      host: 'web.example.com',
      username: 'ops',
      mosh: true,
      moshCommand: 'mosh-server new -p 60000:60010',
    );
    expect(mosh.dataJson()['protocol'], 'ssh');
    final read = HostEntry.fromJson('h', mosh.dataJson());
    expect((read.mosh, read.moshCommand), (true, 'mosh-server new -p 60000:60010'));
  });

  test('the arrow keys follow the cursor key mode', () {
    final sent = <String>[];
    final terminal = Terminal(onOutput: sent.add)..keyInput(TerminalKey.arrowUp);
    terminal
      ..write('\x1b[?1h')
      ..keyInput(TerminalKey.arrowUp);
    expect(sent, ['\x1b[A', '\x1bOA']);
  });

  testWidgets('Mosh is turned on in the host editor, with the command and its ports', (tester) async {
    tester.window(const Size(1000, 2600));
    final vault = await tester.vaultWith([
      HostEntry(id: 'h1', name: 'Web', host: 'web.example.com', username: 'ops', password: testSecret()),
    ]);
    HostEntry host() => vault.entry<HostEntry>('h1')!;
    Future<void> openEditor() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(localized(HostEditorPage(key: UniqueKey(), vault: vault, host: host())));
      await tester.pumpAndSettle();
    }

    await openEditor();
    await tester.openPart('part-protocol');
    expect(byKey('moshCommand'), findsNothing);
    await tester.tapKey('mosh');
    expect(tester.widget<TextFormField>(byKey('moshCommand')).controller!.text, defaultMoshCommand);
    await tester.tapKey('saveHost');
    expect((host().mosh, host().moshCommand), (true, null));

    const ports = '$defaultMoshCommand -p 60000:60010';
    await openEditor();
    expect(find.text('SSH, Mosh'), findsOneWidget);
    await tester.type('moshCommand', ports);
    await tester.tapKey('saveHost');
    expect(host().moshCommand, ports);
  });

  testWidgets("a host that joins a group takes the group's Mosh command, unless it has its own", (tester) async {
    tester.window(const Size(1000, 2600));
    const ofGroup = 'mosh-server new -p 60000:60010';
    final vault = await tester.vaultWith([
      sampleHost('web'),
      const GroupEntry(id: 'g', name: 'Lab', mosh: true, moshCommand: ofGroup),
      const GroupEntry(id: 'p', name: 'Plain'),
    ]);
    HostEntry host() => vault.entry<HostEntry>('web')!;
    String shown() => tester.widget<TextFormField>(byKey('moshCommand')).controller!.text;
    Future<void> openIn(String group) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(localized(HostEditorPage(key: UniqueKey(), vault: vault, host: host())));
      await tester.pumpAndSettle();
      await tester.type('hostGroup', group);
    }

    await openIn('Lab');
    await tester.openPart('part-protocol');
    expect(shown(), ofGroup);
    await tester.tapKey('saveHost');
    expect((host().group, host().moshCommand), ('Lab', null));
    expect(SessionSettings.of(vault, host()).moshCommand, ofGroup);

    await openIn('Plain');
    await tester.tapKey('saveHost');
    expect((host().group, host().moshCommand), ('Plain', null));

    const own = 'mosh-server new -p 61000';
    await openIn('Lab');
    await tester.openPart('part-protocol');
    await tester.type('moshCommand', own);
    await tester.type('hostGroup', 'Plain');
    await tester.tapKey('saveHost');
    expect((host().group, host().moshCommand), ('Plain', own));
  });

  testWidgets('the example of a Mosh port is not cut off in large text', (tester) async {
    tester.window(const Size(600, 2600));
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.pumpWidget(
      localized(
        HostEditorPage(vault: vault, host: vault.hosts.single),
        locale: 'he',
      ),
    );
    await tester.pumpAndSettle();
    await tester.openPart('part-protocol');
    await tester.tapKey('mosh');
    final help = tester.renderObject<RenderParagraph>(find.textContaining('-p 60000:60010'));
    expect(help.didExceedMaxLines, isFalse);
  });

  testWidgets('the editor says when a jump host or a proxy, also of the group, keeps Mosh from working', (
    tester,
  ) async {
    tester.window(const Size(1000, 2600));
    final web = sampleHost('web', group: 'prod').dataJson();
    final vault = await tester.vaultWith([
      sampleHost('gate'),
      HostEntry.fromJson('web', {...web, 'own_mosh': true}),
      HostEntry.fromJson('direct', {...web, 'own_mosh': true, 'no_jump_host': true}),
      const GroupEntry(id: 'g', name: 'prod', jumpHostId: 'gate'),
    ]);
    final warning = find.textContaining('so its terminal cannot open with Mosh');
    for (final (id, shown) in [('web', findsOneWidget), ('direct', findsNothing)]) {
      await tester.pumpWidget(
        localized(HostEditorPage(key: UniqueKey(), vault: vault, host: vault.entry<HostEntry>(id))),
      );
      await tester.pumpAndSettle();
      expect(warning, shown, reason: id);
    }
  });

  testWidgets('a host with Mosh keeps it in a copy, and uses it only for its own terminal over SSH', (tester) async {
    const command = 'mosh-server new -p 60000:60010';
    final web = HostEntry(
      id: 'web',
      name: 'Web',
      host: 'web.example.com',
      username: 'ops',
      password: testSecret(),
      mosh: true,
      moshCommand: command,
      telnet: const TelnetAccess(),
    );
    final vault = await tester.vaultWith([
      web,
      HostEntry(id: 'db', name: 'Db', host: 'db', username: 'ops', password: testSecret(), jumpHostId: 'web'),
    ]);
    final copy = web.copyWith(id: 'copy', name: 'Web copy');
    expect((copy.mosh, copy.moshCommand), (true, command));

    late BuildContext context;
    await tester.pumpWidget(
      localized(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final target = (await connectionTargetFor(context, vault, web))!;
    expect((target.mosh, target.moshCommand), (true, command));
    expect(target.withStartupCommand('ls').mosh, isTrue);
    expect(target.signingInWith(const LoginDetails(username: 'root')).mosh, isTrue);
    expect(target.withoutMosh().mosh, isFalse);
    if (!context.mounted) return;
    expect((await connectionTargetFor(context, vault, web, protocol: ConnectionProtocol.telnet))!.mosh, isFalse);
    if (!context.mounted) return;
    final behind = (await connectionTargetFor(context, vault, vault.entry<HostEntry>('db')!))!;
    expect((behind.mosh, behind.jump!.mosh), (false, false));
  });

  Future<void> panel(
    WidgetTester tester,
    TerminalSession session, {
    bool phone = false,
    VoidCallback? onPlainSsh,
  }) async {
    addTearDown(session.dispose);
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: TerminalPanel(session: session, showKeyBar: phone, onReconnect: () {}, onPlainSsh: onPlainSsh),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('a silent server is told in the status line, and over a phone terminal', (tester) async {
    SilentSession session(Duration? silence) => SilentSession(moshTarget, silence)..state = SessionState.connected;
    await panel(tester, session(null));
    expect(find.textContaining('Mosh'), findsOneWidget);
    expect(find.byKey(const ValueKey('lastContact')), findsNothing);
    await panel(tester, session(const Duration(seconds: 12)));
    expect(find.text('Last contact 12 s ago'), findsOneWidget);
    await panel(tester, session(const Duration(minutes: 5, seconds: 3)), phone: true);
    expect(find.text('Last contact 5 min ago'), findsOneWidget);
    await panel(tester, session(const Duration(hours: 9)), phone: true);
    expect(find.text('Last contact 9 h ago'), findsOneWidget);
  });

  testWidgets('a connection Mosh cannot make offers plain SSH', (tester) async {
    var plain = 0;
    TerminalSession failed(ConnectProblem problem) => TerminalSession(moshTarget)
      ..state = SessionState.closed
      ..problem = problem;
    await panel(tester, failed(ConnectProblem.moshBlocked), onPlainSsh: () => plain++);
    expect(find.textContaining('UDP ports 60000 to 61000'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('plainSsh')));
    expect(plain, 1);
    await panel(tester, failed(ConnectProblem.authFailed), onPlainSsh: () => plain++);
    expect(find.byKey(const ValueKey('plainSsh')), findsNothing);
  });
}
