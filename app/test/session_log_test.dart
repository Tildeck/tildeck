import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/session_log.dart';

import 'log_support.dart';
import 'test_secrets.dart';

Future<bool> _trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

void main() {
  test('a log keeps the text, without colors, cursor moves, titles, or controls', () {
    expect(
      SessionLog.plainText('\x1b]0;web: ~\x07\x1b[1;32mops@web\x1b[0m:~\$ ls\r\n\x1b[2Kfile\x07.txt\r\n\x1b(B'),
      'ops@web:~\$ ls\nfile.txt\n',
    );
  });

  test('an escape sequence that arrives in pieces leaves nothing in the log', () async {
    final dir = await Directory.systemTemp.createTemp('tildeck-logs');
    addTearDown(() => dir.delete(recursive: true));
    final log = await SessionLog.open(dir, 'x', DateTime(2026));
    const output = 'a\x1b[31mred\x1b[0m\x1b]0;title\x1b\\ b\x1b(Bc\r\nd';
    output.split('').forEach(log.add);
    log
      ..add('\n')
      ..add('\x1b]0;')
      ..add('never ends ' * 1000)
      ..add('still here');
    await log.close();
    final text = await log.file.readAsString();
    expect(text, startsWith('ared bc\nd\n'));
    expect(text, endsWith('still here'));
  });

  test('what a program copies to the clipboard is not in the log, however long it is', () async {
    final (logs, _) = await newLogs();
    final log = await logs.start('x', DateTime(2026));
    log.add('before \x1b]52;c;');
    for (var i = 0; i < 20; i++) {
      log.add('c2VjcmV0' * 100);
    }
    log
      ..add('\x1b')
      ..add('\\after');
    await log.close();
    expect(await log.file.readAsString(), 'before after');
  });

  group('a password the app typed', () {
    Future<String> logged(List<String> passwords, Iterable<String> output) async {
      final (logs, _) = await newLogs();
      final log = await logs.start('x', DateTime(2026));
      passwords.forEach(log.hide);
      output.forEach(log.add);
      await log.close();
      return log.file.readAsString();
    }

    final secret = testSecret();
    final start = secret.substring(0, 9), next = secret[9], end = secret.substring(9);

    test('is blanked, however its echo is cut into pieces and wrapped', () async {
      for (final (name, echo) in [
        ('at once', secret),
        ('between two lines', '$start\r\n$end'),
        ('by readline', '$start \r$end'),
        ('by readline, which goes back over the space', '$start \b$end'),
        ('by zsh, which writes the next character twice', '$start$next\r$end'),
        ('by zsh, before the last character', '${secret.substring(0, 23)}${secret[23]}\r${secret[23]}'),
        ('in colour', '\x1b[31m$start\x1b[0m\x1b[K\x1b[31m$end\x1b[0m'),
      ]) {
        final output = 'before\r\n\$ $echo\r\n${secret[23]}: $secret: command not found\r\nafter\r\n\$ ';
        for (final pieces in [
          [output],
          output.split(''),
          [output.substring(0, 18), output.substring(18)],
        ]) {
          expect(
            await logged([secret], pieces) ==
                'before\n\$ ********\n${secret[23]}: ********: command not found\nafter\n\$ ',
            isTrue,
            reason: 'wrapped $name, in ${pieces.length} pieces',
          );
        }
      }
    });

    test('is blanked in full beside one that starts alike, and with characters a pattern would read', () async {
      const alike = 'ops.(a+)[b]', longer = 'ops.(a+)[b]|c\$';
      expect(await logged([alike, longer], '$longer $alike $longer\n'.split('')), '******** ******** ********\n');
    });

    test('does not hold back other text for long, or take it for the password', () async {
      final text = '$start and then more\r\n${secret.toLowerCase()}!\r\n';
      expect(await logged([secret], text.split('')) == text.replaceAll('\r', ''), isTrue);
    });

    test('is not written in part when its echo is never finished', () async {
      expect((await logged([secret], ['\$ $start'])).trim(), '\$');
    });

    test('is not remembered once the log forgets the passwords or ends', () async {
      final (logs, _) = await newLogs();
      final log = await logs.start('x', DateTime(2026));
      log
        ..hide('typed-by-the-app')
        ..forgetPasswords()
        ..add('typed-by-the-app');
      await log.close();
      expect(await log.file.readAsString(), 'typed-by-the-app');
    });
  });

  test('logs are off by default and kept in the settings', () {
    expect(const DeviceSettings().sessionLogs, isFalse);
    final on = const DeviceSettings().copyWith(sessionLogs: true);
    expect(DeviceSettings.fromJson(on.toJson()), on);
  });

  test('a file from before the question about closing keeps asking', () {
    expect(DeviceSettings.fromJson(const {}).confirmClose, isTrue);
    final off = const DeviceSettings().copyWith(confirmClose: false);
    expect(DeviceSettings.fromJson(off.toJson()), off);
  });

  test("a session's output goes to its log file, named by time and target", () async {
    final dir = await Directory.systemTemp.createTemp('tildeck-logs');
    addTearDown(() => dir.delete(recursive: true));
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    Socket? device;
    server.listen((s) => device = s);
    final target = ConnectionTarget(
      host: '127.0.0.1',
      port: server.port,
      username: '',
      protocol: ConnectionProtocol.telnet,
    );
    final session = TerminalSession(target);
    session.log = await SessionLog.open(dir, target.label, DateTime(2026, 10, 2, 9, 5, 7));
    final file = session.log!.file;
    unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
    await _until(() => session.state == SessionState.connected && device != null);
    device!.add('\x1b[31mrouter>\x1b[0m show ver\r\nIOS 15\r\n'.codeUnits);
    await _until(() => session.terminal.buffer.getText().contains('IOS 15'));
    session.disconnect();
    await server.close();
    await _until(() => file.existsSync() && file.readAsStringSync().contains('IOS 15'));

    expect(file.uri.pathSegments.last, '2026-10-02 09-05-07 127.0.0.1_${server.port}.log');
    expect(file.readAsStringSync(), 'router> show ver\nIOS 15\n');
  });
}
