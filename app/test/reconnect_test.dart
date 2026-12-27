import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/platform/network_return.dart';
import 'package:tildeck/ssh/history_recorder.dart';
import 'package:tildeck/ssh/reconnection.dart';
import 'package:tildeck/ssh/serial.dart';
import 'package:tildeck/ssh/serial_settings.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/session_marks.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_line.dart';
import 'test_secrets.dart';

Widget app(Widget child) => MaterialApp(
  theme: buildTheme(Brightness.dark),
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: Scaffold(body: child),
);

void main() {
  late FakeLines lines;
  setUp(() => lines = FakeLines());

  Future<TerminalSession> connected(WidgetTester tester, {ConnectionTarget target = serialTarget}) async {
    final session = lines.session(target: target)
      ..markText = (mark) => switch (mark) {
        SessionMark.dropped => 'LOST',
        SessionMark.reconnected => 'BACK',
      };
    addTearDown(session.dispose);
    unawaited(session.start(offlineConnector(), refuseHostKey));
    await tester.pump();
    expect(session.state, SessionState.connected);
    return session;
  }

  testWidgets('a dropped connection comes back in the same terminal, without a widget drawing it', (tester) async {
    final session = await connected(tester);
    session
      ..rename('Lab switch')
      ..terminal.resize(80, 24);
    lines.opened.single.send('before the drop');
    await tester.pump();
    lines.opened.single.drop();
    await tester.pump();
    expect((session.reconnecting, session.reconnectIn, session.reconnectAttempt), (true, 2, 1));

    await tester.pump(const Duration(seconds: 1));
    expect(session.reconnectIn, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(session.state, SessionState.connected);
    expect(session.displayName, 'Lab switch');
    lines.opened.last.send('after it');
    await tester.pump();
    final screen = screenOf(session).trimRight().split('\n').map((line) => line.trimRight()).toList();
    expect(screen, ['before the drop', 'LOST', 'BACK', 'after it']);

    lines.opened.last.drop();
    await tester.pump();
    expect(session.reconnectAttempt, 2, reason: 'a connection that ends at once counts as another attempt');
    await tester.pump(const Duration(seconds: 5));
    lines.clock = lines.clock.add(steadyConnection);
    lines.opened.last.drop();
    await tester.pump();
    expect(session.reconnectAttempt, 1, reason: 'a connection that lasted starts the count again');
    session.cancelReconnect();
  });

  testWidgets('a server that ends each connection at once is tried again only at the longest wait', (tester) async {
    final session = await connected(tester);
    for (var second = 0; second < 300; second++) {
      lines.opened.last.drop();
      await tester.pump(const Duration(seconds: 1));
    }
    expect(lines.opened.length, inInclusiveRange(10, 1 + reconnectDelays.length + 8));
    expect((session.state, session.reconnecting), (SessionState.closed, true));
    session.cancelReconnect();
  });

  testWidgets('reconnecting a serial line waits until its port is free', (tester) async {
    final events = <String>[];
    var inUse = false;
    SerialLine open(String port, int baudRate, SerialSettings settings) {
      events.add(inUse ? 'refused' : 'opened');
      if (inUse) throw const ConnectException(ConnectProblem.serialFailed);
      inUse = true;
      final done = Completer<void>();
      return SerialLine(
        output: const Stream.empty(),
        write: (_) {},
        done: done.future,
        close: () => Timer(const Duration(milliseconds: 50), () {
          inUse = false;
          if (!done.isCompleted) done.complete();
        }),
      );
    }

    final session = TerminalSession(serialTarget, openSerial: open)..autoReconnect = false;
    unawaited(session.start(offlineConnector(), refuseHostKey));
    await tester.pump();
    unawaited(session.reconnect());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(events, ['opened', 'opened']);
    expect(session.state, SessionState.connected);

    unawaited(session.reconnect());
    session.dispose();
    await tester.pump(const Duration(seconds: 5));
    expect(events, hasLength(2), reason: 'closed while it waited');
  });

  testWidgets('a program that held the screen leaves an ordinary one behind when the connection drops', (tester) async {
    final session = await connected(tester);
    lines.opened.single.send('shell\r\n\x1b[?1049h\x1b[?1000h\x1b[?2004h\x1b[?25l\x1b[41mfull screen\x1b[');
    await tester.pump();
    expect(session.terminal.isUsingAltBuffer, isTrue);
    lines.opened.single.drop();
    await tester.pump();
    expect(session.terminal.isUsingAltBuffer, isFalse);
    expect(session.terminal.mouseMode.name, 'none');
    expect(session.terminal.bracketedPasteMode, isFalse);
    expect(session.terminal.cursorVisibleMode, isTrue);
    expect(screenOf(session).trimRight(), 'shell\nLOST');
    session.cancelReconnect();
  });

  testWidgets('attempts wait longer each time and go on at the last wait until the server is back', (tester) async {
    final session = await connected(tester);
    lines.failure = ConnectProblem.unreachable;
    lines.opened.single.drop();
    await tester.pump();
    final waits = <int>[];
    while (waits.length < 60) {
      waits.add(session.reconnectIn!);
      await tester.pump(Duration(seconds: session.reconnectIn!));
      await tester.pump();
    }
    expect(waits.take(5), [2, 5, 10, 20, 30]);
    expect(waits.skip(5), everyElement(30));
    expect((session.state, session.problem), (SessionState.closed, ConnectProblem.unreachable));

    lines.failure = null;
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(session.state, SessionState.connected);
    expect('BACK'.allMatches(screenOf(session)), hasLength(1));
  });

  testWidgets('coming back to the app, waking, and a network that returns try at once instead of waiting', (
    tester,
  ) async {
    final session = await connected(tester);
    lines.failure = ConnectProblem.unreachable;
    Future<void> waitLong() async {
      while (session.reconnectAttempt < 5) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump();
      expect(session.reconnectIn, 30);
    }

    lines.opened.last.drop();
    await tester.pump();
    await waitLong();
    var tries = lines.attempts;
    Reconnection.tryAllNow();
    await tester.pump();
    expect((lines.attempts, session.reconnectIn), (tries + 1, 5), reason: 'and then the short waits again');

    await waitLong();
    tries = lines.attempts;
    lines.clock = lines.clock.add(const Duration(hours: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect((lines.attempts, session.reconnectIn), (tries + 1, 5), reason: 'the clock jumped while asleep');

    await waitLong();
    tries = lines.attempts;
    var addresses = <String>{};
    final network = NetworkReturn(addresses: () async => addresses)..watchAddresses();
    await tester.pump(const Duration(seconds: 6));
    expect(lines.attempts, tries);
    addresses = {'192.0.2.7'};
    lines.failure = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect((lines.attempts, session.state), (tries + 1, SessionState.connected));

    Reconnection.tryAllNow();
    await tester.pump();
    expect(lines.attempts, tries + 1, reason: 'nothing waits any more');
    network.dispose();
  });

  testWidgets('it stays closed after an exit, a refused sign-in, a cancel, a close, or with it turned off', (
    tester,
  ) async {
    Future<void> staysClosed(TerminalSession session, String reason) async {
      final before = lines.attempts;
      await tester.pump(const Duration(minutes: 2));
      expect(lines.attempts, before, reason: reason);
      expect(session.state, SessionState.closed, reason: reason);
    }

    final cancelled = await connected(tester);
    lines.opened.last.drop();
    await tester.pump();
    cancelled.cancelReconnect();
    await staysClosed(cancelled, 'cancelled');

    final closed = await connected(tester);
    lines.opened.last.drop();
    await tester.pump();
    closed.disconnect();
    await staysClosed(closed, 'disconnected by the user while it waited');

    final off = await connected(tester)
      ..autoReconnect = false;
    lines.opened.last.drop();
    await tester.pump();
    await staysClosed(off, 'turned off');

    final refused = await connected(tester);
    lines.failure = ConnectProblem.authFailed;
    lines.opened.last.drop();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    await staysClosed(refused, 'sign-in refused');

    lines.failure = ConnectProblem.unreachable;
    final never = lines.session();
    addTearDown(never.dispose);
    unawaited(never.start(offlineConnector(), refuseHostKey));
    await tester.pump();
    await staysClosed(never, 'never connected');
  });

  testWidgets('disconnecting ends the wait to reconnect, also when the terminal is drawn again', (tester) async {
    final session = await connected(tester);
    Widget panel() => app(TerminalPanel(session: session, showKeyBar: false, onReconnect: () {}));
    await tester.pumpWidget(panel());
    lines.opened.single.drop();
    await tester.pump();
    expect(session.reconnecting, isTrue);
    session.disconnect();
    expect((session.reconnecting, session.problem), (false, null));
    await tester.pump(const Duration(minutes: 1));

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(panel());
    await tester.pump(const Duration(minutes: 1));
    expect((session.state, lines.attempts), (SessionState.closed, 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a session disconnected before it starts stays closed', (tester) async {
    final session = lines.session()..disconnect();
    addTearDown(session.dispose);
    await session.start(offlineConnector(), refuseHostKey);
    expect((session.state, lines.attempts), (SessionState.closed, 0));
    unawaited(session.reconnect());
    await tester.pump();
    expect(session.state, SessionState.connected);
  });

  testWidgets('a one-time command runs once, and the startup command again after every reconnection', (tester) async {
    final session = await connected(tester, target: serialTarget.withStartupCommand('cd /srv'));
    expect(lines.opened.last.typed, 'cd /srv\r');
    lines.opened.last.drop();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(lines.opened.last.typed, 'cd /srv\r');
    session.disconnect();

    final once = lines.session(target: serialTarget.withStartupCommand('cd /srv'))..runOnce = 'reboot';
    addTearDown(once.dispose);
    unawaited(once.start(offlineConnector(), refuseHostKey));
    await tester.pump();
    expect(lines.opened.last.typed, 'reboot\r');
    lines.opened.last.drop();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(lines.opened.last.typed, 'cd /srv\r');
  });

  testWidgets(
    'what waits for the first connection reaches the server it was meant for, whoever signs in, and no other',
    (tester) async {
      Future<String> typedAfterFailure(List<ConnectionTarget> tried) async {
        final session = lines.session()
          ..runOnce = 'cd /srv'
          ..typeOnce = 'reboot';
        addTearDown(session.dispose);
        lines.failure = ConnectProblem.serialFailed;
        unawaited(session.start(offlineConnector(), refuseHostKey));
        await tester.pump();
        for (final next in tried) {
          expect(session.state, SessionState.closed);
          if (next == tried.last) lines.failure = null;
          unawaited(session.reconnect(next));
          await tester.pump();
        }
        expect(session.state, SessionState.connected);
        return lines.opened.last.typed;
      }

      ConnectionTarget at(String port, {String username = ''}) => ConnectionTarget(
        host: port,
        port: 9600,
        username: username,
        protocol: ConnectionProtocol.serial,
        startupCommand: 'uptime',
      );
      expect(await typedAfterFailure([at('COM3')]), 'cd /srv\rreboot');
      expect(await typedAfterFailure([at('COM3', username: 'root')]), 'cd /srv\rreboot');
      expect(await typedAfterFailure([at('COM4')]), 'uptime\r');
      expect(await typedAfterFailure([at('COM4'), at('COM3')]), 'uptime\r');
    },
  );

  testWidgets("a server's history stays with a reconnection to its address, and is not offered at another", (
    tester,
  ) async {
    final session = await connected(tester);
    session.history = ['systemctl restart app'];
    unawaited(session.reconnect(serialTarget.withStartupCommand('uptime')));
    await tester.pump();
    expect(session.state, SessionState.connected);
    expect(session.history, ['systemctl restart app']);
    unawaited(
      session.reconnect(
        ConnectionTarget(host: 'COM4', port: serialTarget.port, username: '', protocol: ConnectionProtocol.serial),
      ),
    );
    await tester.pump();
    expect(session.state, SessionState.connected);
    expect(session.history, isEmpty);
  });

  testWidgets('output that arrives out of sight marks the session until it is shown', (tester) async {
    final session = await connected(tester)
      ..shown = false;
    expect(session.unread, isFalse);
    lines.opened.single.send('build finished');
    await tester.pump();
    expect(session.unread, isTrue);
    session.shown = true;
    expect(session.unread, isFalse);
    lines.opened.single.send('[sudo] password for ops: ');
    await tester.pump();
    expect(session.unread, isFalse);
    expect(session.waitsForUser, isTrue);
  });

  testWidgets('the banner counts down, cancels, and reconnects by hand', (tester) async {
    final session = await connected(tester);
    var byHand = 0;
    await tester.pumpWidget(app(TerminalPanel(session: session, showKeyBar: false, onReconnect: () => byHand++)));
    lines.opened.single.drop();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Reconnecting in 2 s (attempt 1)'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Reconnecting in 1 s'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cancelReconnect')));
    await tester.pump(const Duration(minutes: 1));
    expect(session.state, SessionState.closed);
    await tester.tap(find.byKey(const ValueKey('reconnectNow')));
    expect(byHand, 1);
    await tester.pumpWidget(const SizedBox());
  });

  test('a line of the app in Hebrew is written in the order a terminal draws it', () async {
    final t = await AppLocalizations.delegate.load(const Locale('he'));
    final line = timedMark('14:05', t.sessionDropped, TextDirection.rtl);
    expect(line, endsWith(' [14:05]'));
    expect(line.substring(0, line.length - 8).split('').reversed.join(), t.sessionDropped);
  });

  test(
    'history: one entry per connection, automatic failures left out, and an end while locked kept',
    () async {
      final dir = await Directory.systemTemp.createTemp('tildeck-reconnect');
      addTearDown(() => dir.delete(recursive: true));
      final secret = testSecret();
      final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await vault.load();
      await vault.create(secret);
      var clock = DateTime.utc(2026, 10, 1, 9);
      final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops', hostId: 'h1'));
      recordHistory(vault, session, now: () => clock);
      void move(SessionState state, {ConnectProblem? problem, int attempt = 0}) => session
        ..state = state
        ..problem = problem
        ..reconnection.attempt = attempt
        ..rename(null);

      move(SessionState.connected);
      vault.lock();
      clock = clock.add(const Duration(minutes: 5));
      move(SessionState.closed, problem: ConnectProblem.disconnected);
      move(SessionState.connecting, attempt: 1);
      move(SessionState.closed, problem: ConnectProblem.unreachable, attempt: 2);
      move(SessionState.connecting, attempt: 2);
      clock = clock.add(const Duration(minutes: 5));
      move(SessionState.connected);
      expect(vault.history, isEmpty);

      await vault.unlock(secret);
      await vault.flush();
      final [second, first] = vault.history;
      expect(first.endedAt!.difference(first.startedAt), const Duration(minutes: 5));
      expect(first.failed, isTrue);
      expect((second.startedAt, second.endedAt), (clock, null));

      move(SessionState.closed);
      await vault.flush();
      expect(vault.history, hasLength(2));
      expect(vault.history.first.failed, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets('a reconnection starts a new connection log and forgets a half typed command', (tester) async {
    final ran = <String>[];
    final session = await connected(tester)
      ..onCommand = ran.add;
    final log = session.connectionLog;
    Future<void> type(String text) async {
      session.terminal.textInput(text);
      lines.opened.last.send(text);
      await tester.pump();
    }

    lines.opened.last.send('ops@web:~\$ ');
    await tester.pump();
    await type('rm -r ');
    lines.opened.last.drop();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(session.connectionLog, isNot(same(log)));

    lines.opened.last.send('ops@web:~\$ ');
    await tester.pump();
    await type('uptime');
    session.terminal.textInput('\r');
    lines.opened.last.send('\r\n');
    await tester.pump();
    expect(ran, ['uptime'], reason: 'the listener stays with the session');
  });
}
