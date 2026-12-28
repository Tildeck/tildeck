import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/server_usage.dart';

import 'fake_usage.dart';

const _database = ListeningPort(5432, reach: PortReach.server, address: '127.0.0.1');

void main() {
  late FakeUsage source;
  late ServerMonitor monitor;
  var shown = true;
  final watcher = Object();

  setUp(() {
    shown = true;
    source = FakeUsage();
    monitor = ServerMonitor(source, isShown: () => shown);
  });

  int asked(String question) => source.asked.where((other) => other == question).length;

  testWidgets('nothing is asked until somebody looks, nor while the terminal is hidden', (tester) async {
    await tester.pump(const Duration(seconds: 20));
    expect(source.asked, isEmpty);
    monitor.watch(watcher, UsagePart.totals);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(asked('totals'), 2, reason: 'the CPU share needs two readings');
    expect(monitor.cpu, closeTo(0.22, 0.001));
    expect(monitor.disks.map((disk) => disk.mount), ['/', '/data']);
    expect(source.asked, isNot(contains('processes')));

    shown = false;
    final before = source.asked.length;
    await tester.pump(const Duration(seconds: 30));
    expect(source.asked, hasLength(before));
    shown = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 30));
    expect(source.asked, hasLength(before));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 3));
    expect(source.asked, hasLength(greaterThan(before)));
    expect(
      monitor.samples.last.at.difference(monitor.samples.first.at),
      lessThan(const Duration(seconds: 10)),
      reason: 'the graph has no gap in it',
    );
    shown = false;
    await tester.pump(const Duration(seconds: 30));
    var told = 0;
    monitor.addListener(() => told++);
    source.gate = Completer();
    shown = true;
    monitor.shownAgain();
    expect((monitor.memory, told), (null, 1), reason: 'the old numbers leave before the answer');
    source.gate!.complete();
    source.gate = null;
    await tester.pump(const Duration(seconds: 1));
    monitor.unwatch(watcher);
    final last = source.asked.length;
    await tester.pump(const Duration(seconds: 30));
    expect(source.asked, hasLength(last));
    monitor.dispose();
    expect(source.closed, isTrue);
  });

  testWidgets('a slow server is asked once at a time, and an old answer is not shown as the present', (tester) async {
    monitor.watch(watcher, UsagePart.totals);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(monitor.cpu, isNotNull);
    source.gate = Completer();
    await tester.pump(const Duration(seconds: 3));
    final waiting = source.asked.length;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 3));
    }
    expect(source.asked, hasLength(waiting));
    expect((monitor.cpu, monitor.memory, monitor.disks.length, monitor.samples.length), (null, null, 0, 0));
    expect(monitor.ended, isFalse);
    source.gate!.complete();
    source.gate = null;
    await tester.pump();
    expect(monitor.memory, isNull, reason: 'the late answer is old too');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 3));
    expect(monitor.cpu, isNotNull);
    monitor.dispose();
  });

  testWidgets('processes are read only for their list, with what each used since the reading before', (tester) async {
    monitor.watch(watcher, UsagePart.processes);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final postgres = monitor.processes!.firstWhere((process) => process.name == 'postgres');
    expect((postgres.cpu, postgres.memory, postgres.owner!.user), (0.11, 412 * 1024 * 1024, 'postgres'));
    await tester.pump(const Duration(seconds: 3));
    expect((asked('processes'), asked('commands')), (3, 1));

    expect(await monitor.end(postgres), EndOutcome.sent);
    expect(source.asked, contains('end 812 8120'));
    source.startOffset = 1;
    await tester.pump(const Duration(seconds: 3));
    expect(
      monitor.processes!.map((process) => process.owner),
      everyElement(isNull),
      reason: 'the number belongs to another process now',
    );
    source.endAnswer = 'gone';
    expect(await monitor.end(postgres), EndOutcome.gone);
    source.closed = true;
    expect(await monitor.end(postgres), EndOutcome.unknown);
    monitor.dispose();
  });

  testWidgets('a tunnel takes the same port here, else a free one, and outlives the readings', (tester) async {
    expect(await monitor.openTunnel(_database), isTrue);
    expect(monitor.tunnelTo(_database)!.address, '127.0.0.1:5432');
    expect(await monitor.openTunnel(_database), isTrue);
    expect(source.forwards, hasLength(1), reason: 'one tunnel for each port');
    source.takenPorts.add(9100);
    const metrics = ListeningPort(9100, reach: PortReach.everywhere, address: '0.0.0.0');
    await monitor.openTunnel(metrics);
    expect(monitor.tunnelTo(metrics)!.localPort, 50123);
    final refused = <int>[];
    monitor.onRefused = (port) => refused.add(port.port);
    source.forwards.last.refuse();
    expect(refused, [9100]);

    source.closed = true;
    monitor.watch(watcher, UsagePart.ports);
    await tester.pump();
    expect(monitor.ended, isTrue);
    expect(monitor.tunnels, hasLength(2));
    await monitor.closeTunnel(monitor.tunnelTo(metrics)!);
    expect(source.forwards.map((forward) => forward.isClosed), [false, true]);
    monitor.dispose();
    expect(source.forwards.first.isClosed, isTrue);
  });

  testWidgets('a tunnel that opens after the terminal closed is closed at once', (tester) async {
    final opening = monitor.openTunnel(_database);
    monitor.dispose();
    expect(await opening, isFalse);
    expect(source.forwards.single.isClosed, isTrue);
  });
}
