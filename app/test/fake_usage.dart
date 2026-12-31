import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:tildeck/ssh/containers.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/server_usage.dart';

import 'fake_shell.dart' show SshLikeSession;

class FakeForward implements SSHPortForward {
  FakeForward(this.port, this.refuse);

  @override
  final int port;
  final VoidCallback refuse;
  final _done = Completer<void>();

  @override
  String get host => '127.0.0.1';
  @override
  bool get isClosed => _done.isCompleted;
  @override
  Future<void> get done => _done.future;
  @override
  Future<void> close() async {
    if (!isClosed) _done.complete();
  }
}

typedef FakeProcess = ({int pid, String name, String user, String command, int memory, int share});

const idEnd = '4f0c1d7be2a95836c0f1e2d3b4a5968778695a4b3c2d1e0f1234';

class FakeUsage implements UsageSource {
  final asked = <String>[];
  final forwards = <FakeForward>[];
  final takenPorts = <int>{};
  Completer<void>? gate;
  var closed = false;
  var _readings = 0;
  var endAnswer = 'sent';

  static const _load = [18, 22, 31, 27, 45, 62, 58, 40, 33, 29, 24, 37, 41, 36, 28];

  var startOffset = 0;

  static const _rows = [
    'ok',
    '8033c10e946f$idEnd|shop-web-1|Up 3 days (healthy)|"shop"|"web"|"1"|"shop-web:4"|"8080/tcp"',
    'b41c5a7d9e20$idEnd|shop-db-1|Up 3 days|"shop"|"db"|"1"|"postgres:18"|"5432/tcp"',
    '5e0f7c2a1b38$idEnd|shop-worker-1|Restarting (1) 4 seconds ago|"shop"|"worker"|"1"|"shop-web:4"|""',
    '6558dc0d720b$idEnd|traefik|Up 2 weeks|""|""|""|"traefik:v3"|"0.0.0.0:443->443/tcp"',
    '1d868576aa21$idEnd|grafana|Up 5 hours (unhealthy)|"monitoring"|"grafana"|"1"|"grafana/grafana"|"3000/tcp"',
    '549946ace657$idEnd|backup|Exited (0) 9 hours ago|"monitoring"|"backup"|"1"|"restic/restic"|""',
  ];
  List<String> Function(String access) containerAnswer = (_) => _rows;
  List<String> loadAnswer = const [
    'ok',
    '8033c10e946f$idEnd|18.40%|186.2MiB / 7.6GiB',
    'b41c5a7d9e20$idEnd|9.20%|412.3MiB / 7.6GiB',
    '6558dc0d720b$idEnd|2.00%|48.1MiB / 7.6GiB',
    '1d868576aa21$idEnd|1.20%|96.4MiB / 7.6GiB',
    'cpus 4',
  ];

  List<FakeProcess> processes = const [
    (pid: 812, name: 'postgres', user: 'postgres', command: 'postgres: main writer', memory: 412, share: 11),
    (pid: 1204, name: 'node', user: 'deploy', command: 'node /srv/shop/server.js', memory: 388, share: 7),
    (pid: 640, name: 'nginx', user: 'www-data', command: 'nginx: worker process', memory: 24, share: 2),
    (pid: 1, name: 'systemd', user: 'root', command: '/sbin/init', memory: 13, share: 0),
  ];

  int get _busy {
    var sum = 0;
    for (var i = 0; i < _readings; i++) {
      sum += _load[i % _load.length];
    }
    return sum;
  }

  String get _cpu => 'cpu  $_busy 0 0 ${_readings * 100 - _busy} 0 0 0 0 0 0';

  @override
  int get pageSize => 1024 * 1024;

  @override
  Future<List<String>> ask(String question) async {
    asked.add(question);
    await gate?.future;
    if (closed) throw const UsageEnded();
    switch (question.split(' ').first) {
      case 'totals':
        _readings++;
        return [_cpu, 'MemTotal: 8150000 kB', 'MemAvailable: ${4700000 - _load[_readings % 15] * 9000} kB'];
      case 'disk':
        return [
          'Filesystem 1024-blocks Used Available Capacity Mounted on',
          '/dev/sda1 80000000 $usedOnRoot 23200000 71% /',
          '/dev/sdb1 500000000 190000000 310000000 38% /data',
        ];
      case 'processes':
        return [
          _cpu,
          for (final process in processes)
            '${process.pid} ${process.share * _readings} ${process.pid * 10 + startOffset} ${process.memory} ${process.name}',
        ];
      case 'commands':
        return [for (final process in processes) '${process.pid} ${process.user} ${process.command}'];
      case 'ports':
        return const [
          'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*',
          'LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=640,fd=6))',
          'LISTEN 0 128 127.0.0.1:5432 0.0.0.0:* users:(("postgres",pid=812,fd=5))',
          'LISTEN 0 128 10.0.0.4:9100 0.0.0.0:*',
        ];
      case 'containers':
        return containerAnswer(question.split(' ').last);
      case 'loads':
        return loadAnswer;
      default:
        return [endAnswer];
    }
  }

  @override
  Future<SSHPortForward> forward(ListeningPort port, {required int from, required VoidCallback onRefused}) async {
    if (takenPorts.contains(from)) throw const SocketException('taken');
    if (closed) throw StateError('closed');
    final forward = FakeForward(from == 0 ? 50123 : from, onRefused);
    forwards.add(forward);
    return forward;
  }

  int usedOnRoot = 56800000;
  DiskUse? scannedLast;
  final scanned = <String>[];
  late StreamController<String> scanning;

  @override
  Stream<String> scan(DiskUse disk) {
    scanned.add(disk.mount);
    scannedLast = disk;
    scanning = StreamController();
    return scanning.stream;
  }

  static const _kilobytesInGigabyte = 1024 * 1024;

  void answerScan({bool isPartial = false}) {
    for (final (kind, path, gigabytes) in const [
      ('folder', '/', 54.0),
      ('folder', '/var', 41.2),
      ('folder', '/var/lib', 33.5),
      ('folder', '/var/lib/docker', 31.0),
      ('file', '/var/lib/docker/overlay.img', 30.2),
      ('folder', '/var/log', 6.9),
      ('file', '/var/log/syslog.1', 5.1),
      ('folder', '/srv', 7.4),
      ('folder', '/usr', 3.1),
      ('file', '/swapfile', 2.0),
    ]) {
      scanning.add('$kind ${(gigabytes * _kilobytesInGigabyte).round()} $path');
    }
    if (isPartial) scanning.add('unread');
    scanning.add('done');
  }

  @override
  Future<void> close() async => closed = true;
}

class UsageSession extends SshLikeSession {
  UsageSession(super.target);

  ServerMonitor? monitor;
  ContainerMonitor? docker;

  @override
  ServerMonitor? get usage => monitor;

  @override
  ContainerMonitor? get containers => docker;

  void show(ServerMonitor? monitor) {
    this.monitor = monitor;
    notifyListeners();
  }
}
