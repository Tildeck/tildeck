import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/platform/background_connections.dart';
import 'package:tildeck/platform/network_return.dart';
import 'package:tildeck/ssh/silence_watch.dart';

import 'shell_harness.dart';

class _Line {
  _Line({this.pings = true}) {
    watch = SilenceWatch(
      interval: const Duration(minutes: 1),
      takeHeard: () {
        final now = heard;
        heard = false;
        return now;
      },
      ping: () {
        asked++;
        if (!answers || !pings) return Completer<void>().future;
        heard = true;
        return Future.value();
      },
      close: () {
        closed = true;
        watch.stop();
      },
    );
    addTearDown(watch.stop);
  }

  late final SilenceWatch watch;
  final bool pings;
  var answers = true;
  var heard = false;
  var asked = 0;
  var closed = false;
}

void main() {
  const within = Duration(seconds: 5);

  testWidgets('a check closes the connections that no longer answer, and only those', (tester) async {
    final alive = _Line(), dead = _Line(), neverAnswered = _Line(pings: false);
    await tester.pump();
    expect(
      [
        for (final line in [alive, neverAnswered]) line.watch.latency.value != null,
      ],
      [true, false],
    );
    dead.answers = false;
    var closed = SilenceWatch.closeSilent(within: within);
    await tester.pump(const Duration(seconds: 4));
    expect(dead.closed, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(await closed, isTrue);
    expect((alive.closed, dead.closed, neverAnswered.closed), (false, true, false));

    closed = SilenceWatch.closeSilent(within: within);
    await tester.pump(within);
    expect(await closed, isFalse);
    alive.watch.stop();
    neverAnswered.watch.stop();
  });

  testWidgets('a check asked for during another one has the same answer', (tester) async {
    final dead = _Line();
    await tester.pump();
    dead.answers = false;
    final checks = Future.wait([SilenceWatch.closeSilent(within: within), SilenceWatch.closeSilent(within: within)]);
    await tester.pump(within);
    expect(await checks, [true, true]);
  });

  testWidgets('a server that is busy sending counts as one that answers', (tester) async {
    final busy = _Line();
    await tester.pump();
    busy.answers = false;
    final closed = SilenceWatch.closeSilent(within: within);
    await tester.pump(const Duration(seconds: 1));
    busy.heard = true;
    await tester.pump(within);
    expect((await closed, busy.closed), (false, false));
    busy.watch.stop();
  });

  testWidgets('three quiet intervals close a connection without a check', (tester) async {
    final line = _Line();
    await tester.pump(const Duration(minutes: 1));
    line.answers = false;
    await tester.pump(const Duration(minutes: 3));
    expect(line.closed, isFalse);
    await tester.pump(const Duration(minutes: 1));
    expect(line.closed, isTrue);
  });

  testWidgets('a computer that wakes looks at its connections at once', (tester) async {
    final line = _Line();
    await tester.pump();
    line.answers = false;
    var slept = Duration.zero;
    await withClock(Clock(() => DateTime(2026).add(slept)), () async {
      final network = NetworkReturn(addresses: () async => const {})..watchAddresses();
      addTearDown(network.dispose);
      await tester.pump(const Duration(seconds: 30));
      expect(line.closed, isFalse, reason: 'it did not sleep');
      slept = const Duration(hours: 1);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 10));
      expect(line.closed, isTrue);
      network.dispose();
    });
  });

  testWidgets('a computer on another network looks at its connections at once, though none waits to retry', (
    tester,
  ) async {
    final line = _Line();
    await tester.pump();
    var addresses = {'192.0.2.7'};
    final network = NetworkReturn(addresses: () async => addresses)..watchAddresses();
    addTearDown(network.dispose);
    line.answers = false;
    await tester.pump(const Duration(seconds: 15));
    expect(line.closed, isFalse, reason: 'the network is the same');
    addresses = {'198.51.100.7'};
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 9));
    line.heard = true;
    await tester.pump(const Duration(seconds: 1));
    expect(line.closed, isFalse, reason: 'a VPN needs a moment to follow');
    addresses = {'203.0.113.7'};
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 10));
    expect(line.closed, isTrue);
    network.dispose();
  });

  testWidgets('coming back to the app after a connection was lost tells of the battery limit, once', (tester) async {
    backgroundConnectionsSupported = true;
    addTearDown(() => backgroundConnectionsSupported = Platform.isAndroid);
    const channel = MethodChannel('tildeck/background');
    final asked = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return call.method == 'limitedInBackground' ? true : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final shell = await Shell.start(tester, size: const Size(360, 740));
    final hint = find.textContaining('Android limits Tildeck in the background');

    Future<void> leave(Duration away) async {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump(away);
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump(within);
      await shell.settle();
    }

    final line = _Line();
    await shell.settle();
    await leave(const Duration(seconds: 30));
    expect(hint, findsNothing, reason: 'nothing was lost');

    line.answers = false;
    await leave(const Duration(seconds: 30));
    expect(line.closed, isTrue);
    expect(hint, findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(SnackBarAction), matching: find.text('Open')));
    await shell.settle();
    expect(asked, contains('openAppSettings'));
    expect(hint, findsNothing);

    final another = _Line();
    await shell.settle();
    another.answers = false;
    await leave(const Duration(seconds: 30));
    expect(another.closed, isTrue);
    expect(hint, findsNothing, reason: 'it is said only once');
  });
}
