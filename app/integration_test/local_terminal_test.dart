import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_pty/flutter_pty.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tildeck/local/local_shell.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

Future<bool> trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

Future<void> until(TerminalSession session, bool Function() done, String what) async {
  for (var i = 0; i < 300; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('timed out waiting for $what; the screen:\n${session.terminal.buffer.getText().trimRight()}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final shells = Platform.isWindows ? findLocalShells() : const <LocalShell>[];
  LocalShell shell(LocalShellKind kind) => shells.firstWhere((s) => s.kind == kind);

  testWidgets('Windows has Windows PowerShell and Command Prompt', (tester) async {
    expect(shells.map((s) => s.kind), containsAll([LocalShellKind.windowsPowerShell, LocalShellKind.cmd]));
  }, skip: !Platform.isWindows);

  Future<TerminalSession> open(LocalShell s, {int width = 100, int height = 30}) async {
    final session = TerminalSession(ConnectionTarget.local(s, 'test'))..autocomplete = false;
    session.terminal.resize(width, height);
    unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), trust));
    await until(session, () => session.state != SessionState.connecting, 'the shell');
    expect(session.state, SessionState.connected, reason: 'the shell started (problem: ${session.problem})');
    return session;
  }

  testWidgets('Windows PowerShell runs commands, in the home folder, at the terminal size', (tester) async {
    final session = await open(shell(LocalShellKind.windowsPowerShell));
    addTearDown(session.dispose);
    // Only the shell's answers have the sum and the sizes.
    session.run(r'"sum:$(40 + 2) cols:$($Host.UI.RawUI.WindowSize.Width) at:$((Get-Location).Path)"');
    final home = Platform.environment['USERPROFILE']!;
    await until(
      session,
      () => session.terminal.buffer.getText().contains('sum:42 cols:100 at:$home'),
      'the answer',
    );

    session.terminal.resize(80, 24);
    session.run(r'"now:$($Host.UI.RawUI.WindowSize.Width)"');
    await until(session, () => session.terminal.buffer.getText().contains('now:80'), 'the new size');

    session.run('exit');
    await until(session, () => session.state == SessionState.closed, 'the end');
    expect(session.problem, isNull, reason: 'the shell ended on its own');
  }, skip: !Platform.isWindows);

  testWidgets('Command Prompt sees the whole environment', (tester) async {
    final session = await open(shell(LocalShellKind.cmd));
    addTearDown(session.dispose);
    session.run('set /a 40+2 & echo  root:%SystemRoot%');
    final root = Platform.environment['SystemRoot'] ?? Platform.environment['SYSTEMROOT']!;
    await until(session, () => session.terminal.buffer.getText().contains('42 root:$root'), 'the answer');
  }, skip: !Platform.isWindows);

  testWidgets('PowerShell 7 opens a prompt', (tester) async {
    final session = await open(shell(LocalShellKind.pwsh));
    addTearDown(session.dispose);
    session.run(r'"sum:$(40 + 2) version:$($PSVersionTable.PSVersion.Major)"');
    await until(session, () => session.terminal.buffer.getText().contains('sum:42 version:7'), 'the answer');
  }, skip: !shells.any((s) => s.kind == LocalShellKind.pwsh));

  testWidgets('a shell starts in a folder with a name outside ASCII, and its last words arrive', (tester) async {
    final name = String.fromCharCodes(const [0x5e9, 0x5dc, 0x5d5, 0x5dd, 0xe9]);
    final root = await Directory.systemTemp.createTemp('tildeck-shell');
    addTearDown(() => root.delete(recursive: true));
    final home = await Directory('${root.path}\\$name').create();
    final pty = Pty.start(
      shell(LocalShellKind.cmd).executable,
      arguments: const ['/c', r'echo x> made-here& if exist ..\%HOME_NAME%\made-here echo last words'],
      environment: {...Platform.environment, 'HOME_NAME': name},
      workingDirectory: home.path,
    );
    final output = StringBuffer();
    pty.output.listen((bytes) => output.write(utf8.decode(bytes, allowMalformed: true)));
    expect(await pty.exitCode, 0);
    expect(File('${home.path}\\made-here').existsSync(), isTrue);
    expect('$output', contains('last words'));
  }, skip: !Platform.isWindows);

  testWidgets('a terminal that ended ignores typing, resizing and killing', (tester) async {
    final pty = Pty.start(
      shell(LocalShellKind.cmd).executable,
      arguments: const ['/c', 'exit 3'],
      environment: Platform.environment,
    );
    final pid = pty.pid;
    expect(await pty.exitCode, 3);
    pty.write(utf8.encode('x'));
    pty.resize(30, 90);
    expect((pty.kill(), pty.pid), (false, pid));
  }, skip: !Platform.isWindows);

  testWidgets('closing a terminal ends the programs started in it', (tester) async {
    Future<int> pings() async {
      final list = await Process.run('tasklist', const ['/FI', 'IMAGENAME eq PING.EXE', '/NH']);
      return 'PING.EXE'.allMatches('${list.stdout}').length;
    }

    final before = await pings();
    final session = await open(shell(LocalShellKind.cmd));
    session.run('ping -n 300 127.0.0.1');
    await until(session, () => session.terminal.buffer.getText().contains('TTL='), 'the first answer');
    expect(await pings(), before + 1);
    session.dispose();
    for (var i = 0; i < 100 && await pings() > before; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await pings(), before);
  }, skip: !Platform.isWindows);
}
