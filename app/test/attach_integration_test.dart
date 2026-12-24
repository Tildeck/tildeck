import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/file_store.dart' show randomHex;
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/platform/clipboard_files.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_line.dart' show screenOf;
import 'shell_harness.dart';

final _env = Platform.environment;
final _host = _env['TILDECK_TEST_SSH_HOST'];

void main() {
  final skip = _host == null
      ? (_env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('files given to a terminal', skip: skip, () {
    late Shell shell;
    late TerminalSession session;

    Future<void> connect(WidgetTester tester) async {
      shell = await Shell.start(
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
      await shell.tap('host-server');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => find.byType(TerminalPanel).evaluate().isNotEmpty, 'the terminal');
      session = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
      await shell.until(() => session.state == SessionState.connected, 'the connection');
      addTearDown(TransferCenter.instance.clearEnded);
    }

    Future<void> drop(WidgetTester tester, List<String> paths) async {
      Future<void> send(String method, Object arguments) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );
      final at = tester.getCenter(find.byType(TerminalPanel));
      await send('entered', [at.dx, at.dy]);
      await send('updated', [at.dx, at.dy]);
      await tester.pump();
      await send('performOperation', paths);
    }

    testWidgets('a dropped file is uploaded beside the terminal, a taken name asks, and the path waits', (
      tester,
    ) async {
      await connect(tester);
      final name = 'dropped ${randomHex(6)}.txt';
      final file = (await tester.runAsync(() async {
        final folder = await Directory.systemTemp.createTemp('tildeck-attach');
        addTearDown(() => folder.delete(recursive: true));
        return File('${folder.path}/$name').writeAsString('first');
      }))!;
      await drop(tester, [file.path]);
      await shell.until(() => screenOf(session).replaceAll('\n', '').contains("$name' "), 'the path at the prompt');
      expect(shell.shows('tab-1'), isFalse, reason: 'no files tab was opened');
      expect(session.commands.isEmpty, isTrue);

      await tester.runAsync(() => file.writeAsString('second'));
      session.terminal.textInput('\x15');
      await drop(tester, [file.path]);
      await shell.until(() => shell.shows('conflictKeepBoth'), 'the question');
      await shell.tap('conflictKeepBoth');
      await shell.until(() => screenOf(session).replaceAll('\n', '').contains("(2).txt' "), 'the new name');
      session.terminal.textInput('\x15cat dropped*; rm dropped*\r');
      await shell.until(() => screenOf(session).contains('second'), 'both files');
      expect(screenOf(session), contains('first'));
    });

    testWidgets('a pasted picture is only its owner\'s to read', (tester) async {
      clipboardFilesSupported = true;
      const channel = MethodChannel('tildeck/clipboard');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'png': Uint8List.fromList([1, 2, 3]),
        },
      );
      addTearDown(() {
        clipboardFilesSupported = Platform.isWindows || Platform.isAndroid;
        messenger.setMockMethodCallHandler(channel, null);
      });
      await connect(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      final path = RegExp(r'/tmp/tildeck-[0-9a-f]+/picture-[0-9-]+\.png ');
      String screen() => screenOf(session).replaceAll('\n', '');
      await shell.until(() => path.hasMatch(screen()), 'the path at the prompt');
      final folder = File(path.stringMatch(screen())!.trim()).parent.path;
      session.terminal.textInput('\x15stat -c mode=%a $folder; rm -r $folder\r');
      await shell.until(() => screen().contains('mode=700'), 'the permissions of the folder');
    });
  });
}
