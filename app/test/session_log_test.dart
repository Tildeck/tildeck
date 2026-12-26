import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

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
  test('an escape sequence that arrives in pieces leaves nothing in the log', () async {
    final (logs, _) = await newLogs();
    final log = await logs.start(label: 'x');
    const output = 'a\x1b[1;31mred\x1b[0m\x1b]0;title\x1b\\ b\x1b]0;web: ~\x07\x1b(Bc\x07\r\n\x1b[2Kd';
    output.split('').forEach(log.add);
    log
      ..add('\n')
      ..add('\x1b]0;')
      ..add('never ends ' * 1000)
      ..add('still here');
    await log.close();
    final text = await utf8.decodeStream(logs.copyOf((await logs.saved()).single));
    expect(text, startsWith('ared bc\nd\n'));
    expect(text, endsWith('still here'));
  });

  test('what a program copies to the clipboard is not in the log, however long it is', () async {
    final (logs, _) = await newLogs();
    final log = await logs.start(label: 'x');
    log.add('before \x1b]52;c;');
    for (var i = 0; i < 20; i++) {
      log.add('c2VjcmV0' * 100);
    }
    log
      ..add('\x1b')
      ..add('\\after');
    await log.close();
    expect(await onlyTextIn(logs), 'before after');
  });

  group('a password the app typed', () {
    Future<String> logged(List<String> passwords, Iterable<String> output) async {
      final (logs, _) = await newLogs();
      final log = await logs.start(label: 'x');
      log.hide(passwords);
      output.forEach(log.add);
      await log.close();
      return onlyTextIn(logs);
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

    test('is not written in part when its echo is never finished, but a last word that only starts alike is', () async {
      expect((await logged([secret], ['\$ $start'])).trim(), '\$');
      expect((await logged(['tuesday-$secret'], ['logout\r\n'])) == 'logout\n', isTrue);
    });
  });

  group('the settings of a device', () {
    test('save no sessions until the user turns it on, and then keep them for a month', () {
      const fresh = DeviceSettings();
      expect((fresh.sessionLogs, fresh.sessionLogDays), (false, 30));
      expect(DeviceSettings.fromJson(fresh.toJson()), fresh);
      final chosen = fresh.copyWith(sessionLogs: true, sessionLogDays: () => null);
      expect(DeviceSettings.fromJson(chosen.toJson()), chosen);
    });

    test('from before keep what the user chose', () {
      (bool, int?) after(Map<String, Object?> saved) {
        final settings = DeviceSettings.fromJson(saved);
        return (settings.sessionLogs, settings.sessionLogDays);
      }

      expect(after({}), (false, 30));
      expect(after({'session_logs': false}), (false, 30));
      expect(after({'session_logs': true}), (true, null), reason: 'it kept logs for ever');
      expect(after({'session_logs': true, 'session_log_days': 7}), (true, 7));
      expect(after({'session_logs': false, 'session_log_days': 365}), (false, 365));
    });

    test('that cannot be read delete no logs', () async {
      final dir = await Directory.systemTemp.createTemp('tildeck-settings');
      addTearDown(() => dir.delete(recursive: true));
      for (final damaged in ['{"sess', 'null', '[]', '']) {
        final store = DeviceSettingsStore(
          resolveFile: () async => File('${dir.path}/settings.json')..writeAsStringSync(damaged),
        );
        await store.loaded;
        expect((store.value.sessionLogs, store.value.sessionLogDays), (false, null), reason: damaged);
      }
    });
  });

  test('a file from before the question about closing keeps asking', () {
    expect(DeviceSettings.fromJson(const {}).confirmClose, isTrue);
    final off = const DeviceSettings().copyWith(confirmClose: false);
    expect(DeviceSettings.fromJson(off.toJson()), off);
  });

  test("a session's output goes to its log, which has its own name when it is copied", () async {
    final (logs, _) = await newLogs();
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
    final log = session.log = await logs.start(label: target.label, at: DateTime(2026, 10, 2, 9, 5, 7));
    unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
    await _until(() => session.state == SessionState.connected && device != null);
    device!.add('\x1b[31mrouter>\x1b[0m show ver\r\nIOS 15\r\n'.codeUnits);
    await _until(() => session.terminal.buffer.getText().contains('IOS 15'));
    session.disconnect();
    await server.close();
    await log.close();

    final saved = (await logs.saved()).single;
    expect(saved.address, target.label);
    expect(saved.fileName, '2026-10-02 09-05-07 127.0.0.1_${server.port}.log');
    expect((await logs.read(saved)).text, 'router> show ver\nIOS 15\n');
  });
}
