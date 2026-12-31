import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'disk_scan.dart';
import 'limited_output.dart';
import 'server_usage.dart';
import 'shared_connection.dart';

abstract interface class UsageSource {
  int get pageSize;
  Future<List<String>> ask(String question);
  Future<SSHPortForward> forward(ListeningPort port, {required int from, required VoidCallback onRefused});
  Stream<String> scan(DiskUse disk);
  Future<void> close();
}

class SshUsageSource implements UsageSource {
  SshUsageSource._(this._client, this._channel) {
    _channel.stderr.listen((_) {});
    _linesIn(_channel.stdout.map(_counted)).listen(_heard, onError: (_) {}, onDone: _ended);
  }

  static const _patience = Duration(seconds: 10);

  static Future<SshUsageSource?> open(SSHClient client, {bool givesWay = true}) async {
    final opening = client.execute(usageCommand).then((channel) => SshUsageSource._(client, channel));
    Future<void> close() => opening.then((source) => source.close(), onError: (_) {});
    if (givesWay) giveWayOn(client, close);
    try {
      final ready = opening.then((source) => source._ready.future);
      if (await ready.timeout(_patience, onTimeout: () => false)) return await opening;
    } catch (_) {
      return null;
    }
    close().ignore();
    return null;
  }

  final SSHClient _client;
  final SSHSession _channel;
  final _ready = Completer<bool>();
  final _random = Random.secure();
  var _closed = false;
  Future<void> _last = Future.value();
  ({String mark, List<String> lines, Completer<List<String>> done})? _question;

  @override
  int pageSize = 4096;

  bool hasDocker = false;

  var _receivedSinceAsked = 0;

  Uint8List _counted(Uint8List piece) {
    _receivedSinceAsked += piece.length;
    if (_receivedSinceAsked <= mostCommandOutput) return piece;
    _ended();
    _channel.channel.destroy();
    return Uint8List(0);
  }

  void _heard(String line) {
    if (!_ready.isCompleted) {
      final words = line.split(' ');
      if (words.first != usageReady || words.length < 2) return;
      pageSize = int.tryParse(words[1]) ?? pageSize;
      hasDocker = words.last == 'docker';
      return _ready.complete(true);
    }
    final question = _question;
    if (question == null) return;
    if (line != question.mark) return question.lines.add(line);
    _question = null;
    question.done.complete(question.lines);
  }

  void _ended() {
    _closed = true;
    if (!_ready.isCompleted) _ready.complete(false);
    _question?.done.completeError(const UsageEnded());
    _question = null;
  }

  @override
  Future<List<String>> ask(String question) {
    final answer = _last.then((_) {
      if (_closed) throw const UsageEnded();
      final mark = [for (var i = 0; i < 4; i++) _random.nextInt(1 << 32).toRadixString(16)].join('-');
      final done = Completer<List<String>>();
      _question = (mark: mark, lines: [], done: done);
      _receivedSinceAsked = 0;
      _channel.write(utf8.encode('$mark $question\n'));
      return done.future;
    });
    _last = answer.then((_) {}, onError: (_) {});
    return answer;
  }

  @override
  Future<SSHPortForward> forward(ListeningPort port, {required int from, required VoidCallback onRefused}) =>
      _client.forwardLocalPort(port.destination, port.port, bindPort: from, onConnectionError: (_, _) => onRefused());

  @override
  Stream<String> scan(DiskUse disk) {
    final opening = _client.execute(diskScanCommand(disk));
    final lines = StreamController<String>(onCancel: () => opening.then(_end, onError: (_) {}));
    opening.then((channel) {
      channel.stderr.listen((_) {});
      lines.addStream(_linesIn(channel.stdout)).whenComplete(lines.close).ignore();
    }, onError: (Object e) => (lines..addError(e)).close()).ignore();
    return lines.stream;
  }

  static Stream<String> _linesIn(Stream<Uint8List> output) =>
      output.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());

  static Future<void> _end(SSHSession channel) async {
    channel.stdin.close().ignore();
    await channel.done.timeout(_patience, onTimeout: () {}).catchError((_) {});
    channel.channel.destroy();
  }

  @override
  Future<void> close() {
    _ended();
    return _end(_channel);
  }
}

class UsageEnded implements Exception {
  const UsageEnded();
}

enum UsagePart { totals, processes, ports, containers }

enum EndOutcome { sent, refused, gone, unknown }

typedef UsageSample = ({DateTime at, double cpu, double memory});

class ServerProcess {
  const ServerProcess({
    required this.pid,
    required this.start,
    required this.name,
    required this.cpu,
    required this.memory,
    this.owner,
  });

  final int pid;
  final int start;
  final String name;
  final double cpu;
  final int memory;
  final ProcessOwner? owner;
}

class ServerTunnel {
  ServerTunnel._(this.port, this._forward);

  final ListeningPort port;
  final SSHPortForward _forward;

  int get localPort => _forward.port;
  String get address => '127.0.0.1:$localPort';
}

class ServerMonitor extends ChangeNotifier {
  ServerMonitor(this._source, {required this.isShown});

  final UsageSource _source;
  final bool Function() isShown;

  static const _every = Duration(seconds: 3);
  static const _untilSecondReading = Duration(seconds: 1);
  static const _pause = Duration(seconds: 10);
  static const _everyDisk = Duration(seconds: 30);
  static const _everyList = Duration(seconds: 12);
  static const mostSamples = 60;

  final _watchers = <Object, UsagePart>{};
  final _askedAt = <String, DateTime>{};
  Timer? _next;
  var _asking = false;
  var _disposed = false;

  UsagePart chosenPart = UsagePart.processes;
  bool ended = false;
  double? cpu;
  MemoryUse? memory;
  List<DiskUse> disks = const [];
  final samples = <UsageSample>[];
  List<ServerProcess>? processes;
  List<ListeningPort>? ports;

  CpuTimes? _cpuBefore;
  DateTime? _readAt;
  ({int total, Map<int, ProcessReading> of})? _processesBefore;
  Map<(int, int), ProcessOwner> _owners = const {};

  void watch(Object watcher, UsagePart part) {
    _watchers[watcher] = part;
    scheduleMicrotask(_look);
  }

  void shownAgain() => _look();

  void unwatch(Object watcher) => _watchers.remove(watcher);

  bool get _isWanted =>
      _watchers.isNotEmpty &&
      isShown() &&
      !const {AppLifecycleState.hidden, AppLifecycleState.paused}.contains(SchedulerBinding.instance.lifecycleState);

  void _look() {
    _next?.cancel();
    if (_disposed || ended) return;
    if (_asking) {
      if (_isOld && memory != null) _forget();
    } else if (_isWanted) {
      if (_isOld) _forget();
      _asking = true;
      _read().then((_) {}, onError: (_) => ended = true).whenComplete(() {
        _asking = false;
        if (_isOld) _forget();
        _changed();
      }).ignore();
    }
    _next = Timer(_needsSecondReading ? _untilSecondReading : _every, _look);
  }

  bool get _needsSecondReading => _isWanted && (_cpuBefore == null || cpu == null);

  bool get _isOld => switch (_readAt) {
    final last? => clock.now().difference(last) > _pause,
    null => false,
  };

  void _forget() {
    cpu = null;
    memory = null;
    disks = const [];
    processes = null;
    ports = null;
    samples.clear();
    _askedAt.clear();
    _cpuBefore = null;
    _processesBefore = null;
    _changed();
  }

  Future<void> _read() async {
    final now = _readAt = clock.now();
    final totals = await _source.ask('totals');
    final times = parseCpu(totals);
    memory = parseMemory(totals);
    cpu = cpuShare(_cpuBefore, times);
    _cpuBefore = times;
    if ((cpu, memory) case (final cpu?, final memory?)) {
      samples.add((at: now, cpu: cpu, memory: memory.used / memory.total));
      if (samples.length > mostSamples) samples.removeAt(0);
    }
    if (_isDue('disk', _everyDisk)) disks = parseDisks(await _source.ask('disk'));
    if (_watchers.containsValue(UsagePart.processes)) await _readProcesses();
    if (_watchers.containsValue(UsagePart.ports) && _isDue('ports', _everyList)) {
      ports = parsePorts(await _source.ask('ports'));
    }
  }

  bool _isDue(String question, Duration every) {
    final now = clock.now();
    if (_askedAt[question] case final last? when now.difference(last) < every) return false;
    _askedAt[question] = now;
    return true;
  }

  Future<void> _readProcesses() async {
    final lines = await _source.ask('processes');
    final readings = parseProcesses(lines, pageSize: _source.pageSize);
    if (_isDue('commands', _everyList)) {
      final owners = parseOwners(await _source.ask('commands'));
      _owners = {for (final reading in readings) (reading.pid, reading.start): ?owners[reading.pid]};
    }
    final total = parseCpu(lines)?.total ?? 0;
    final before = _processesBefore;
    final elapsed = before == null ? 0 : total - before.total;
    double shareOf(ProcessReading now) {
      final then = before?.of[now.pid];
      if (then == null || then.start != now.start || elapsed <= 0) return 0;
      return ((now.ticks - then.ticks) / elapsed).clamp(0.0, 1.0);
    }

    processes = [
      for (final reading in readings)
        ServerProcess(
          pid: reading.pid,
          start: reading.start,
          name: reading.name,
          cpu: shareOf(reading),
          memory: reading.memory,
          owner: _owners[(reading.pid, reading.start)],
        ),
    ];
    _processesBefore = (total: total, of: {for (final reading in readings) reading.pid: reading});
  }

  Future<EndOutcome> end(ServerProcess process) async {
    try {
      final answer = await _source.ask('end ${process.pid} ${process.start}');
      _look();
      return EndOutcome.values.asNameMap()[answer.firstOrNull] ?? EndOutcome.unknown;
    } on UsageEnded {
      return EndOutcome.unknown;
    }
  }

  DiskScan? scan;
  bool showsScan = false;

  void scanDisk(DiskUse disk) {
    dropScan();
    scan = DiskScan(disk, _source.scan(disk));
  }

  void dropScan() {
    scan?.dispose();
    scan = null;
  }

  final tunnels = <ServerTunnel>[];
  void Function(ListeningPort port)? onRefused;
  final _opening = <ListeningPort>{};

  ServerTunnel? tunnelTo(ListeningPort port) => tunnels.where((tunnel) => tunnel.port == port).firstOrNull;
  bool isOpening(ListeningPort port) => _opening.contains(port);

  Future<bool> openTunnel(ListeningPort port) async {
    if (tunnelTo(port) != null || !_opening.add(port)) return true;
    _changed();
    void refused() {
      if (!_disposed) onRefused?.call(port);
    }

    try {
      SSHPortForward forward;
      try {
        forward = await _source.forward(port, from: port.port, onRefused: refused);
      } on SocketException {
        forward = await _source.forward(port, from: 0, onRefused: refused);
      }
      if (_disposed) {
        await forward.close();
        return false;
      }
      tunnels.add(ServerTunnel._(port, forward));
      return true;
    } catch (_) {
      return false;
    } finally {
      _opening.remove(port);
      _changed();
    }
  }

  Future<void> closeTunnel(ServerTunnel tunnel) async {
    tunnels.remove(tunnel);
    _changed();
    await tunnel._forward.close();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _next?.cancel();
    dropScan();
    for (final tunnel in tunnels) {
      tunnel._forward.close().ignore();
    }
    _source.close().ignore();
    super.dispose();
  }
}
