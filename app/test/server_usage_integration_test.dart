import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/disk_scan.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/server_usage.dart';
import 'package:tildeck/ssh/shared_connection.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];

final target = ConnectionTarget(
  host: host ?? '',
  port: int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222,
  username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
  password: env['TILDECK_TEST_SSH_PASSWORD'],
);

Future<bool> _trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

const DiskUse _wholeDisk = (mount: '/', used: 1024 * 1024 * 1024, free: 0);

Future<SSHClient> connect() => SshConnector(knownHosts: MemoryKnownHosts()).connect(target, promptHostKey: _trust);

Future<String> run(SSHClient client, String command) async => utf8.decode(await client.run(command)).trim();

Future<int> scriptOf(SSHClient client) async => int.parse(await run(client, r"pgrep -P $PPID -f '[t]ildeck-ready'"));

Future<List<SSHSession>> fillChannels(SSHClient client) async {
  final open = <SSHSession>[];
  try {
    while (open.length < 40) {
      open.add(await client.execute('sleep 60'));
    }
  } on SSHChannelOpenError catch (_) {}
  expect(open.length, lessThan(40), reason: 'the server has a limit');
  return open;
}

Future<void> until(Future<bool> Function() done, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!await done()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('server usage', skip: skip, () {
    late SSHClient client;

    setUp(() async {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
      client = await connect();
      addTearDown(client.close);
    });

    test('a real server answers every question', () async {
      final source = (await SshUsageSource.open(client))!;
      addTearDown(source.close);
      final totals = await source.ask('totals');
      expect(parseCpu(totals)!.total, greaterThan(0));
      expect(parseMemory(totals)!.used, greaterThan(0));
      expect(parseDisks(await source.ask('disk')).first.mount, '/');
      final processes = parseProcesses(await source.ask('processes'), pageSize: source.pageSize);
      expect(processes.map((process) => process.pid), contains(1));
      expect(processes.map((process) => process.pid), isNot(contains(await scriptOf(client))));
      expect(parseOwners(await source.ask('commands'))[1]!.user, 'root');
      expect(parsePorts(await source.ask('ports')).map((port) => port.port), contains(target.port));
    });

    test('ending a process needs its number and its start, and the right to do it', () async {
      final source = (await SshUsageSource.open(client))!;
      addTearDown(source.close);
      final pid = int.parse(await run(client, r'sleep 7531 >/dev/null 2>&1 & echo $!'));
      Future<ProcessReading?> find(int pid) async => parseProcesses(
        await source.ask('processes'),
        pageSize: source.pageSize,
      ).where((process) => process.pid == pid).firstOrNull;
      final sleeping = (await find(pid))!;
      expect(await source.ask('end $pid ${sleeping.start + 1}'), ['gone']);
      expect(await find(pid), isNotNull);
      expect(await source.ask('end $pid ${sleeping.start}'), ['sent']);
      await until(() async => await find(pid) == null, 'the process to end');
      final first = (await find(1))!;
      expect(await source.ask('end 1 ${first.start}'), ['refused']);
    });

    test('a disk is scanned with the names and sizes of what fills it', () async {
      final made = await run(client, 'mktemp -d "/tmp/scan me XXXXXX"');
      addTearDown(() => run(client, "rm -rf '$made'"));
      await run(client, 'mkdir "$made/it\'s" && head -c 30000000 /dev/zero > "$made/it\'s/big file"');
      final source = (await SshUsageSource.open(client))!;
      addTearDown(source.close);
      final scan = DiskScan(_wholeDisk, source.scan(_wholeDisk));
      addTearDown(scan.dispose);
      await until(() async => scan.state != ScanState.running, 'the scan');
      DiskItem inside(DiskItem folder, String name) => folder.items.singleWhere((item) => item.name == name);
      final file = inside(inside(inside(inside(scan.root!, 'tmp'), made.split('/').last), "it's"), 'big file');
      expect(file.isFolder, isFalse);
      expect(file.size, inInclusiveRange(30000000, 31000000));
      expect(scan.isPartial, isTrue, reason: 'the folder of root is closed to others');
    });

    test('a scan whose reading was killed in the middle says that it is not whole', () async {
      final killed = await run(client, 'mktemp -d /tmp/killed-XXXXXX');
      addTearDown(() => run(client, 'rm -rf $killed'));
      await run(
        client,
        "printf '%s\\n' '#!/bin/sh' 'echo \"9\t/\"' 'kill -9 \$\$' > $killed/du && chmod 755 $killed/du",
      );
      final channel = await client.execute('PATH=$killed:\$PATH ${diskScanCommand(_wholeDisk)}');
      final answer = StringBuffer();
      channel.stdout.listen((bytes) => answer.write(utf8.decode(bytes)));
      await until(() async => '$answer'.endsWith('done\n'), 'the scan');
      channel.stdin.close().ignore();
      expect('$answer', 'root /\nfolder 9 /\nunread\ndone\n');
    });

    test('a scan that is stopped, or loses its connection, ends on the server', () async {
      final watching = await connect();
      addTearDown(watching.close);
      const endless = r'while :; do echo "4	/a/file"; done';
      final slow = await run(watching, 'mktemp -d /tmp/slow-XXXXXX');
      addTearDown(() => run(watching, 'rm -rf $slow'));
      await run(watching, "printf '%s\\n' '#!/bin/sh' '$endless' > $slow/du && chmod 755 $slow/du");
      Future<int> running() async => int.parse(await run(watching, "ps -ef | grep -c '[s]low-.*/du' || true"));
      for (final end in [
        (SSHClient client, SSHSession scan) => scan.stdin.close(),
        (client, _) async => client.close(),
      ]) {
        final scanning = await connect();
        addTearDown(scanning.close);
        final channel = await scanning.execute('PATH=$slow:\$PATH ${diskScanCommand(_wholeDisk)}');
        channel.stdout.listen((_) {}, onError: (_) {});
        channel.stderr.listen((_) {}, onError: (_) {});
        await until(() async => await running() > 0, 'the scan to start');
        await end(scanning, channel);
        await until(() async => await running() == 0, 'the scan to end');
      }
    });

    test('nothing stays on the server when the connection breaks', () async {
      final watching = await connect();
      addTearDown(watching.close);
      final source = (await SshUsageSource.open(client))!;
      final script = await scriptOf(client);
      Future<String> state() => run(watching, 'test -d /proc/$script && echo runs || echo ended');
      expect(await state(), 'runs');
      client.socket.destroy();
      await until(() async => await state() == 'ended', 'the script to end');
      await expectLater(source.ask('totals'), throwsA(isA<UsageEnded>()));
    });

    test('a server that is short of channels gives the one of the readings to files', () async {
      final source = (await SshUsageSource.open(client))!;
      await fillChannels(client);
      final sftp = await openSftpOn(client);
      expect(await sftp.absolute('.'), isNotEmpty);
      await expectLater(source.ask('totals'), throwsA(isA<UsageEnded>()));
    });

    test('files that open while the readings only start get the channel too', () async {
      final open = await fillChannels(client);
      open.last.kill(SSHSignal.TERM);
      await open.last.done;
      final starting = SshUsageSource.open(client);
      final sftp = await openSftpOn(client);
      expect(await sftp.absolute('.'), isNotEmpty);
      final source = await starting;
      if (source != null) await expectLater(source.ask('totals'), throwsA(isA<UsageEnded>()));
    });

    test('a terminal reads the usage of a Linux server, until it is turned off', () async {
      final session = TerminalSession(target)..os = HostOs.alpine;
      addTearDown(session.dispose);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
      await until(() async => session.usage != null, 'the readings');
      final monitor = session.usage!..watch(session, UsagePart.ports);
      await until(() async => monitor.cpu != null && monitor.ports != null, 'the numbers');
      final sshd = monitor.ports!.firstWhere((port) => port.port == target.port);
      expect(await monitor.openTunnel(sshd), isTrue);
      final local = monitor.tunnelTo(sshd)!.localPort;
      final socket = await Socket.connect('127.0.0.1', local);
      expect(utf8.decode(await socket.first), startsWith('SSH-2.0'));
      socket.destroy();
      session.readUsage(false);
      expect(session.usage, isNull);
      await until(() async {
        try {
          (await Socket.connect('127.0.0.1', local)).destroy();
          return false;
        } on SocketException {
          return true;
        }
      }, 'the tunnel to close');
      expect(session.state, SessionState.connected);
    });

    test('turning on the history of the server still reads it when channels are short', () async {
      final session = TerminalSession(target)
        ..os = HostOs.alpine
        ..readsServerHistory = false;
      addTearDown(session.dispose);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
      await until(() async => session.usage != null, 'the readings');
      await run(session.client!, r'echo "uptime" >> ~/.bash_history');
      await fillChannels(session.client!);
      session.readServerHistory(true);
      await until(() async => session.history.isNotEmpty, 'the history');
    });

    test('a system that is not Linux is not asked', () async {
      final session = TerminalSession(target)..os = HostOs.freebsd;
      addTearDown(session.dispose);
      unawaited(session.start(SshConnector(knownHosts: MemoryKnownHosts()), _trust));
      await until(() async => session.history.isNotEmpty || session.state == SessionState.connected, 'the terminal');
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(session.usage, isNull);
    });
  });
}
