import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/pace.dart';

const _chunk = 32 * 1024;

class _Link {
  _Link(this.tester, {required this.bytesPerSecond, required this.roundTrip})
    : pace = Pace(now: () => tester.binding.clock.now().microsecondsSinceEpoch);

  final WidgetTester tester;
  int bytesPerSecond;
  final Duration roundTrip;
  final Pace pace;
  int _freeAt = 0;
  int arrived = 0;

  Future<void> _answer(int length) {
    final now = tester.binding.clock.now().microsecondsSinceEpoch;
    _freeAt = (_freeAt > now ? _freeAt : now) + length * 1000000 ~/ bytesPerSecond;
    return Future.delayed(Duration(microseconds: _freeAt - now) + roundTrip, () => arrived += length);
  }

  Future<void> send(PaceLane lane, int length, {Future<void> Function()? request}) async {
    final turn = await lane.turn(length);
    var answered = false;
    try {
      await (request ?? () => _answer(length))();
      answered = true;
    } finally {
      lane.ended(turn, answered: answered);
    }
  }

  PaceLane large() {
    final lane = PaceLane(pace);
    Future<void> goOn() async {
      while (true) {
        await send(lane, _chunk);
      }
    }

    for (var i = 0; i < Pace.most ~/ _chunk; i++) {
      goOn().ignore();
    }
    return lane;
  }

  Future<double> shareUsed() async {
    final before = arrived;
    await tester.pump(const Duration(seconds: 5));
    return (arrived - before) / 5 / bytesPerSecond;
  }
}

void main() {
  testWidgets('a slow connection is used in full with little on the way', (tester) async {
    final link = _Link(tester, bytesPerSecond: 1000 * 1000, roundTrip: const Duration(milliseconds: 50));
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    expect(link.pace.onTheWay, lessThan(200 * 1000));
    expect(await link.shareUsed(), greaterThan(0.97));
    lane.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a fast connection to a far server is filled', (tester) async {
    final link = _Link(tester, bytesPerSecond: 5 * 1000 * 1000, roundTrip: const Duration(milliseconds: 240));
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    expect(await link.shareUsed(), greaterThan(0.97));
    lane.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a connection that turns slow gets less on the way, and more again when it is fast', (tester) async {
    final link = _Link(tester, bytesPerSecond: 10 * 1000 * 1000, roundTrip: const Duration(milliseconds: 50));
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    final much = link.pace.onTheWay;
    link.bytesPerSecond = 1000 * 1000;
    await tester.pump(const Duration(seconds: 6));
    expect(link.pace.onTheWay, lessThan(much ~/ 4));
    link.bytesPerSecond = 10 * 1000 * 1000;
    await tester.pump(const Duration(seconds: 3));
    expect(link.pace.onTheWay, greaterThan(much ~/ 2));
    lane.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a small file is asked for before the rest of a large one', (tester) async {
    final link = _Link(tester, bytesPerSecond: 1000 * 1000, roundTrip: const Duration(milliseconds: 50));
    final large = link.large();
    await tester.pump(const Duration(seconds: 3));
    final small = PaceLane(link.pace);
    var answered = false;
    link.send(small, 2000).then((_) => answered = true).ignore();
    await tester.pump(const Duration(milliseconds: 300));
    expect(answered, isTrue);
    small.close();
    large.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('requests that fail at once say nothing about the speed', (tester) async {
    final link = _Link(tester, bytesPerSecond: 1000 * 1000, roundTrip: const Duration(milliseconds: 50));
    final broken = PaceLane(link.pace);
    for (var i = 0; i < 100; i++) {
      link.send(broken, _chunk, request: () => throw StateError('closed')).ignore();
    }
    await tester.pump(const Duration(milliseconds: 1));
    expect(link.pace.onTheWay, 0);
    broken.close();
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    expect(await link.shareUsed(), greaterThan(0.97));
    lane.close();
    await tester.pump(const Duration(seconds: 1));
  });
}
