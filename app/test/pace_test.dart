import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/pace.dart';

const _chunk = 32 * 1024;

class _Line {
  _Line(this.tester, {required this.bytesPerSecond});

  final WidgetTester tester;
  int bytesPerSecond;
  int _freeAt = 0;
  var otherProgramRuns = true;

  Duration carry(int length) {
    final now = tester.binding.clock.now().microsecondsSinceEpoch;
    _freeAt = (_freeAt > now ? _freeAt : now) + length * 1000000 ~/ bytesPerSecond;
    return Duration(microseconds: _freeAt - now);
  }

  void otherProgram({required int onTheWay, required Duration roundTrip}) {
    Future<void> goOn() async {
      while (otherProgramRuns) {
        await Future<void>.delayed(carry(_chunk) + roundTrip);
      }
    }

    for (var i = 0; i < onTheWay ~/ _chunk; i++) {
      goOn().ignore();
    }
  }
}

class _Link {
  _Link(WidgetTester tester, {required int bytesPerSecond, required Duration roundTrip})
    : this.over(_Line(tester, bytesPerSecond: bytesPerSecond), roundTrip: roundTrip);

  _Link.over(this.line, {required this.roundTrip})
    : pace = Pace(now: () => line.tester.binding.clock.now().microsecondsSinceEpoch);

  final _Line line;
  Duration roundTrip;
  final Pace pace;
  int arrived = 0;

  WidgetTester get tester => line.tester;

  Future<void> _answer(int length) => Future.delayed(line.carry(length) + roundTrip, () => arrived += length);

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

  Future<double> shareUsed({Duration during = const Duration(seconds: 5)}) async {
    final before = arrived;
    await tester.pump(during);
    return (arrived - before) / during.inSeconds / line.bytesPerSecond;
  }
}

void main() {
  testWidgets('a slow connection is used in full with little on the way', (tester) async {
    final link = _Link(tester, bytesPerSecond: 1000 * 1000, roundTrip: const Duration(milliseconds: 50));
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    expect(link.pace.onTheWay, lessThan(300 * 1000));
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
    link.line.bytesPerSecond = 1000 * 1000;
    await tester.pump(const Duration(seconds: 6));
    expect(link.pace.onTheWay, lessThan(much ~/ 2));
    link.line.bytesPerSecond = 10 * 1000 * 1000;
    await tester.pump(const Duration(seconds: 3));
    expect(link.pace.onTheWay, greaterThan(much ~/ 2));
    lane.close();
    await tester.pump(const Duration(seconds: 1));
  });

  for (final (name, bytesPerSecond, milliseconds) in [
    ('near', 5 * 1000 * 1000, 20),
    ('slow', 2 * 1000 * 1000, 20),
    ('far', 5 * 1000 * 1000, 240),
  ]) {
    testWidgets('two connections share a $name line evenly, whichever came first', (tester) async {
      final line = _Line(tester, bytesPerSecond: bytesPerSecond);
      final roundTrip = Duration(milliseconds: milliseconds);
      final first = _Link.over(line, roundTrip: roundTrip), second = _Link.over(line, roundTrip: roundTrip);
      final earlier = first.large();
      await tester.pump(const Duration(seconds: 5));
      final later = second.large();
      await tester.pump(const Duration(seconds: 12));
      final (a, b) = (first.arrived, second.arrived);
      await tester.pump(const Duration(seconds: 20));
      final (gotA, gotB) = (first.arrived - a, second.arrived - b);
      expect(gotA / (gotA + gotB), closeTo(0.5, 0.1));
      expect(gotA + gotB, greaterThan(0.9 * 20 * bytesPerSecond));
      earlier.close();
      later.close();
      await tester.pump(const Duration(seconds: 2));
    });
  }

  testWidgets('a transfer keeps a good part of a line that another program fills', (tester) async {
    final line = _Line(tester, bytesPerSecond: 5 * 1000 * 1000);
    final link = _Link.over(line, roundTrip: const Duration(milliseconds: 20));
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    line.otherProgram(onTheWay: 1000 * 1000, roundTrip: const Duration(milliseconds: 20));
    await tester.pump(const Duration(seconds: 10));
    expect(await link.shareUsed(during: const Duration(seconds: 20)), greaterThan(0.25));
    lane.close();
    line.otherProgramRuns = false;
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('a connection whose way to the server gets longer is filled again', (tester) async {
    final link = _Link(tester, bytesPerSecond: 10 * 1000 * 1000, roundTrip: const Duration(milliseconds: 5));
    final lane = link.large();
    await tester.pump(const Duration(seconds: 3));
    link.roundTrip = const Duration(milliseconds: 120);
    await tester.pump(const Duration(seconds: 15));
    expect(await link.shareUsed(during: const Duration(seconds: 20)), greaterThan(0.9));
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
