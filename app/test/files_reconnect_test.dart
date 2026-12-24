import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectProblem;
import 'package:tildeck/terminal/terminal_options.dart' show reconnectDelays;
import 'package:tildeck/ui/file_problem.dart';
import 'package:tildeck/ui/transfers_view.dart';

import 'fake_files.dart';

void main() {
  const text = 'a line of a long file\n';
  late FakeServer server;
  late FakeServerBrowser browser;
  late FakeLocalStore here;
  late TransferCenter center;

  setUp(() {
    server = FakeServer({'/home/deploy/big.log': text * 400, '/home/deploy/other.log': text * 400});
    browser = FakeServerBrowser(server);
    here = FakeLocalStore();
    center = TransferCenter();
  });
  tearDown(() => browser.dispose());

  Future<void> show(WidgetTester tester, {double width = 1000}) async {
    windowOf(tester, Size(width, 740));
    await tester.pumpWidget(
      fakeApp(
        Scaffold(
          body: Column(
            children: [
              ListenableBuilder(
                listenable: browser,
                builder: (_, _) => BrowserProblemBar(browser: browser),
              ),
              Expanded(child: TransferList(center: center)),
              TransferStrip(center: center),
            ],
          ),
        ),
      ),
    );
    await browser.start();
    await tester.pump();
  }

  Future<Transfer> downloading(WidgetTester tester, String name) async {
    here
      ..writesWaitFor = Completer()
      ..writesUntilGate = 2;
    final entry = browser.entries.firstWhere((entry) => entry.name == name);
    final transfer = center.copy([entry], from: server, to: here, folder: '/me').single;
    await tester.pump();
    expect(transfer.done, 2048);
    return transfer;
  }

  Future<void> drop(WidgetTester tester) async {
    server.drop();
    here.writesWaitFor!.complete();
    here.writesWaitFor = null;
    await tester.pump();
  }

  Future<void> seconds(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
  }

  String shown(String key) => find.byKey(ValueKey(key)).evaluate().map((e) => (e.widget as Text).data!).single;

  testWidgets('a finished download that is no longer there says so instead of opening nothing', (tester) async {
    windowOf(tester, const Size(1000, 740));
    final platform = FakeFilesPlatform();
    await tester.pumpWidget(
      fakeApp(
        Scaffold(
          body: TransferList(center: center, platform: platform),
        ),
      ),
    );
    center.copy([server.entries['/home/deploy/big.log']!], from: server, to: here, folder: '/me');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final open = find.byKey(const ValueKey('openTransfer-big.log'));
    await tester.tap(open);
    await tester.pump();
    expect(platform.did, ['open /me/big.log']);
    await here.removeFile('/me/big.log');
    for (final button in [open, find.byKey(const ValueKey('showTransfer-big.log'))]) {
      await tester.tap(button);
      await tester.pump();
      expect(find.text('big.log is no longer in the folder it was saved to.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(platform.did, ['open /me/big.log']);
  });

  testWidgets('the sheet of transfers on a phone closes, so that its message can be seen', (tester) async {
    windowOf(tester, const Size(360, 740));
    await tester.pumpWidget(fakeApp(Scaffold(body: TransferStrip(center: center))));
    center.copy([server.entries['/home/deploy/big.log']!], from: server, to: here, folder: '/me');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await here.removeFile('/me/big.log');
    TransferStrip.open(tester.element(find.byType(TransferStrip)), center).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('openTransfer-big.log')));
    await tester.pumpAndSettle();
    expect(find.byType(TransferList), findsNothing);
    expect(find.text('big.log is no longer in the folder it was saved to.'), findsOneWidget);
  });

  testWidgets('files and a download cut off by a drop go on by themselves, and a paused one stays paused', (
    tester,
  ) async {
    await show(tester);
    final paused = await downloading(tester, 'other.log');
    center.pause(paused);
    await tester.pump();
    final cut = await downloading(tester, 'big.log');
    var readFrom = -1;
    server.whenRead = (_) => readFrom = cut.done;
    await drop(tester);
    final arrived = cut.done;
    expect((cut.state, arrived > 0, browser.dropped), (TransferState.interrupted, true, true));
    expect(shown('filesProblem'), contains('Reconnecting in 2 s (1 of ${reconnectDelays.length}).'));
    expect(find.textContaining('Reconnecting in 2 s'), findsNWidgets(3), reason: 'the row and the strip too');

    server
      ..online = true
      ..addFile('/home/deploy/new.log', 'n');
    await seconds(tester, 2);
    expect(cut.state, TransferState.done);
    expect(readFrom, arrived, reason: 'what had arrived is not sent again');
    expect(here.textOf('/me/big.log'), text * 400);
    expect(browser.dropped, isFalse);
    expect(browser.entries.map((e) => e.name), contains('new.log'));
    expect(find.byKey(const ValueKey('filesProblem')), findsNothing);
    expect(paused.state, TransferState.paused);
    await center.cancelAll();
  });

  testWidgets('the waits and their number are those of terminals, and then a manual reconnect resumes the rest', (
    tester,
  ) async {
    await show(tester);
    final cut = await downloading(tester, 'big.log');
    final queued = [
      for (var i = 0; i < 6; i++) center.copy([browser.entries.last], from: server, to: here, folder: '/me/$i').single,
    ];
    await drop(tester);
    for (final (i, wait) in reconnectDelays.indexed) {
      expect(server.reconnection.attempt, i + 1);
      expect(server.reconnection.waiting, wait.inSeconds);
      await seconds(tester, wait.inSeconds);
    }
    expect(server.reconnecting, isFalse);
    expect(shown('filesProblem'), startsWith('Could not reach the server.'));
    expect(queued.every((t) => t.state == TransferState.interrupted), isTrue);
    expect((cut.state, server.holds), (TransferState.interrupted, 1), reason: 'only the tab still holds it');

    server.online = true;
    await tester.tap(find.byKey(const ValueKey('filesReconnect')));
    await seconds(tester, 1);
    expect((cut.state, here.textOf('/me/big.log')), (TransferState.done, text * 400));
    expect(queued.every((t) => t.state == TransferState.done), isTrue);
  });

  testWidgets('with the setting off nothing connects by itself, and Reconnect resumes what was cut off', (
    tester,
  ) async {
    server.mayReconnect = false;
    await show(tester);
    final cut = await downloading(tester, 'big.log');
    await drop(tester);
    await seconds(tester, 60);
    expect((cut.state, browser.dropped), (TransferState.interrupted, true));
    expect(shown('filesProblem'), 'The connection closed. Reconnect to go on.');
    server.online = true;
    await tester.tap(find.byKey(const ValueKey('filesReconnect')));
    await seconds(tester, 1);
    expect(cut.state, TransferState.done);
  });

  testWidgets('a changed server key ends the tries at once, and says why', (tester) async {
    await show(tester);
    final cut = await downloading(tester, 'big.log');
    server.refusal = ConnectProblem.hostKeyRejected;
    await drop(tester);
    await seconds(tester, 2);
    expect(server.reconnecting, isFalse);
    expect(cut.connectProblem, ConnectProblem.hostKeyRejected);
    expect(shown('filesProblem'), contains('was not trusted'));
  });

  testWidgets('after Disconnect all nothing connects again, also not what a drop had cut off', (tester) async {
    await show(tester);
    final cut = await downloading(tester, 'big.log');
    await drop(tester);
    center.disconnectAll();
    browser.disconnect();
    server.online = true;
    await seconds(tester, 60);
    expect((cut.state, browser.dropped), (TransferState.interrupted, true));
    await browser.reconnect();
    await seconds(tester, 1);
    expect(browser.dropped, isFalse);
    expect((cut.state, cut.canResume), (TransferState.interrupted, true), reason: 'the user stopped it');
    center.resume(cut);
    await seconds(tester, 1);
    expect(cut.state, TransferState.done);
  });

  testWidgets('Cancel stops the waiting, and Reconnect now skips it', (tester) async {
    await show(tester, width: 360);
    server.drop();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('filesCancelReconnect')));
    await seconds(tester, 60);
    expect((browser.dropped, server.reconnecting), (true, false));
    server.online = true;
    await tester.tap(find.byKey(const ValueKey('filesReconnect')));
    await tester.pump();
    expect(browser.dropped, isFalse);

    server.drop();
    await tester.pump();
    server.online = true;
    await tester.tap(find.text('Reconnect now'));
    await tester.pump();
    expect((browser.dropped, server.reconnecting), (false, false));
  });

  testWidgets('a download goes on after a drop also when its files tab is closed, and Cancel ends the tries', (
    tester,
  ) async {
    await show(tester);
    final first = await downloading(tester, 'big.log');
    await tester.pumpWidget(const SizedBox());
    browser.dispose();
    await drop(tester);
    expect(first.reconnecting, isTrue);
    server.online = true;
    await seconds(tester, 2);
    expect((first.state, server.holds), (TransferState.done, 0));

    browser = FakeServerBrowser(server);
    await browser.start();
    final second = await downloading(tester, 'other.log');
    browser.dispose();
    await drop(tester);
    await center.cancel(second);
    expect((server.reconnecting, server.holds), (false, 0));
  });

  testWidgets('Resume connects at once instead of waiting', (tester) async {
    await show(tester);
    final cut = await downloading(tester, 'big.log');
    await drop(tester);
    await seconds(tester, 2);
    expect(server.reconnection.waiting, 5);
    server.online = true;
    await tester.tap(find.byKey(const ValueKey('resumeTransfer-big.log')));
    await tester.pump();
    await tester.pump();
    expect(cut.state, TransferState.done);
    expect(server.reconnecting, isFalse);
  });

  List<Transfer> downloadAlso(int count) => [
    for (var i = 0; i < count; i++)
      center.copy([browser.entries.last], from: server, to: here, folder: '/me/$i').single,
  ];

  testWidgets('Cancel also keeps the transfers that wait in the queue from connecting', (tester) async {
    await show(tester);
    final cut = await downloading(tester, 'big.log');
    final others = downloadAlso(6);
    await drop(tester);
    final tries = server.tries;
    await tester.tap(find.byKey(const ValueKey('filesCancelReconnect')));
    server.online = true;
    await seconds(tester, 60);
    expect((server.tries, browser.dropped), (tries, true));
    expect({for (final t in others) t.state}, {TransferState.interrupted});

    await tester.tap(find.byKey(const ValueKey('filesReconnect')));
    await seconds(tester, 1);
    expect(
      {
        for (final t in [cut, ...others]) t.state,
      },
      {TransferState.done},
    );
  });

  testWidgets('with the setting off, the transfers that wait in the queue do not connect either', (tester) async {
    server.mayReconnect = false;
    await show(tester);
    await downloading(tester, 'big.log');
    final others = downloadAlso(6);
    final tries = server.tries;
    await drop(tester);
    server.online = true;
    await seconds(tester, 60);
    expect((server.tries, browser.dropped), (tries, true));
    expect({for (final t in others) t.state}, {TransferState.interrupted});
  });

  testWidgets('a refused sign-in is not tried again for each transfer that waits in the queue', (tester) async {
    await show(tester);
    await downloading(tester, 'big.log');
    final others = downloadAlso(8);
    server.refusal = ConnectProblem.authFailed;
    final tries = server.tries;
    await drop(tester);
    await seconds(tester, 60);
    expect(server.tries, tries + 1);
    expect(
      {for (final t in others) (t.state, t.connectProblem)},
      {(TransferState.interrupted, ConnectProblem.authFailed)},
    );
  });

  Future<Transfer> asking(WidgetTester tester) async {
    here.addFile('/me/big.log', 'mine');
    final entry = browser.entries.firstWhere((entry) => entry.name == 'big.log');
    final transfer = center.copy([entry], from: server, to: here, folder: '/me').single;
    await tester.pump();
    expect(transfer.question, isNotNull);
    return transfer;
  }

  for (final (how, prepare) in <(String, void Function(WidgetTester))>[
    ('the setting off', (_) => server.mayReconnect = false),
    ('a refused sign-in', (_) => server.refusal = ConnectProblem.authFailed),
    ('the tries cancelled', (_) {}),
  ]) {
    testWidgets('with $how, an answer given after a drop does not connect again', (tester) async {
      await show(tester);
      final transfer = await asking(tester);
      final question = transfer.question!;
      prepare(tester);
      server.drop();
      await tester.pump();
      if (how == 'the tries cancelled') await tester.tap(find.byKey(const ValueKey('filesCancelReconnect')));
      await seconds(tester, 5);
      final tries = server.tries;
      server.online = true;
      question.answer(ConflictAnswer.replace);
      await seconds(tester, 60);
      expect((server.tries, browser.dropped), (tries, true));
      expect((transfer.state, transfer.question), (TransferState.interrupted, null));
      expect(here.textOf('/me/big.log'), 'mine');

      center.resume(transfer);
      await seconds(tester, 1);
      expect(transfer.question, isNotNull, reason: 'it asks again');
      transfer.question!.answer(ConflictAnswer.replace);
      await seconds(tester, 1);
      expect((transfer.state, here.textOf('/me/big.log')), (TransferState.done, text * 400));
    });
  }

  testWidgets('a question that a drop took away is asked again once the connection is back', (tester) async {
    await show(tester);
    final transfer = await asking(tester);
    server.drop();
    await tester.pump();
    expect((transfer.question, transfer.reconnecting), (null, true));
    server.online = true;
    await seconds(tester, 2);
    transfer.question!.answer(ConflictAnswer.replace);
    await seconds(tester, 1);
    expect((transfer.state, here.textOf('/me/big.log')), (TransferState.done, text * 400));
  });

  for (final behind in [false, true]) {
    testWidgets('a question opened from the list closes with the drop${behind ? ', also behind another dialog' : ''}', (
      tester,
    ) async {
      await show(tester);
      final transfer = await asking(tester);
      server.mayReconnect = false;
      await tester.tap(find.byKey(const ValueKey('answerTransfer-big.log')));
      await tester.pump();
      final dialog = find.byKey(const ValueKey('conflictDialog'));
      expect(dialog, findsOneWidget);
      if (behind) {
        showDialog<void>(context: tester.element(dialog), builder: (_) => const Text('another question')).ignore();
        await tester.pump();
      }
      server.drop();
      await seconds(tester, 1);
      expect(transfer.state, TransferState.interrupted);
      expect(dialog, findsNothing);
      expect(find.text('another question'), behind ? findsOneWidget : findsNothing);
      expect(here.textOf('/me/big.log'), 'mine');
    });
  }

  testWidgets('the other files of a folder stop too when one asks and the connection drops', (tester) async {
    server
      ..addFile('/home/deploy/site/a.txt', text * 400)
      ..addFile('/home/deploy/site/b.txt', text * 400);
    here
      ..addFile('/me/site/a.txt', 'mine')
      ..writesWaitFor = Completer()
      ..writesUntilGate = 2;
    await show(tester);
    final site = browser.entries.firstWhere((entry) => entry.name == 'site');
    final transfer = center.copy([site], from: server, to: here, folder: '/me').single;
    await tester.pump();
    transfer.question!.answer(ConflictAnswer.replace);
    await tester.pump();
    final question = transfer.question!;
    server.mayReconnect = false;
    server.drop();
    await tester.pump();
    final tries = server.tries;
    server.online = true;
    question.answer(ConflictAnswer.replace);
    here.writesWaitFor!.complete();
    here.writesWaitFor = null;
    await seconds(tester, 5);
    expect((server.tries, transfer.state), (tries, TransferState.interrupted));
  });

  testWidgets('a copy between two servers does not connect the one that dropped while the other answered', (
    tester,
  ) async {
    await show(tester);
    final target = FakeServer()
      ..writesWaitFor = Completer()
      ..writesUntilGate = 2;
    final entry = browser.entries.firstWhere((entry) => entry.name == 'big.log');
    final transfer = center.copy([entry], from: server, to: target, folder: '/home/deploy').single;
    await tester.pump();
    expect(transfer.done, 2048);
    center.pause(transfer);
    await tester.pump();
    target
      ..writesWaitFor = null
      ..mayReconnect = false;
    server.infoWaitsFor = Completer();
    center.resume(transfer);
    await tester.pump();
    target.drop();
    target.online = true;
    final tries = target.tries;
    server.infoWaitsFor!.complete();
    server.infoWaitsFor = null;
    await seconds(tester, 5);
    expect((target.tries, transfer.state), (tries, TransferState.interrupted));
  });

  testWidgets('a file that is being created when the connection ends does not connect again', (tester) async {
    server.addFile('/home/deploy/site/a.txt', 'a');
    await show(tester);
    server.drop();
    server.online = true;
    await seconds(tester, 2);
    expect(browser.dropped, isFalse);
    here.draftsWaitFor = Completer();
    final site = browser.entries.firstWhere((entry) => entry.name == 'site');
    final transfer = center.copy([site], from: server, to: here, folder: '/me').single;
    await tester.pump();
    final tries = server.tries;
    center.disconnectAll();
    browser.disconnect();
    here.draftsWaitFor!.complete();
    here.draftsWaitFor = null;
    await seconds(tester, 5);
    expect((server.tries, browser.store.connected, browser.dropped), (tries, false, true));
    expect(transfer.state, TransferState.interrupted);
  });

  for (final (stop, ending) in [('Pause', TransferState.paused), ('Cancel', TransferState.cancelled)]) {
    testWidgets('$stop while a folder is still being read holds, also when the connection drops then', (tester) async {
      server.addFile('/home/deploy/site/a.txt', 'a');
      await show(tester);
      server.listsWaitFor = Completer();
      final site = browser.entries.firstWhere((entry) => entry.name == 'site');
      final transfer = center.copy([site], from: server, to: here, folder: '/me').single;
      await tester.pump();
      stop == 'Pause' ? center.pause(transfer) : unawaited(center.cancel(transfer));
      server.drop();
      server.listsWaitFor!.complete();
      server.listsWaitFor = null;
      await tester.pump();
      server.online = true;
      await seconds(tester, 10);
      expect(browser.dropped, isFalse);
      expect(transfer.state, ending);
      await center.cancelAll();
    });
  }

  testWidgets('who waits for a download hears of it when it is whole, not when a drop cuts it off', (tester) async {
    await show(tester);
    final heard = <TransferState>[];
    final cut = await downloading(tester, 'big.log');
    cut.finished.then((t) => heard.add(t.state)).ignore();
    await drop(tester);
    expect(heard, isEmpty);
    server.online = true;
    await seconds(tester, 2);
    expect(heard, [TransferState.done]);

    final given = await downloading(tester, 'other.log');
    given.finished.then((t) => heard.add(t.state)).ignore();
    await drop(tester);
    await tester.tap(find.byKey(const ValueKey('filesCancelReconnect')));
    await tester.pump();
    expect(heard, [TransferState.done, TransferState.interrupted]);
  });

  testWidgets('a files tab closed while it waits does not connect again', (tester) async {
    await show(tester);
    server.drop();
    server.online = true;
    final tries = server.tries;
    await tester.pumpWidget(const SizedBox());
    browser.dispose();
    await seconds(tester, 60);
    expect((server.tries, server.reconnecting, server.holds), (tries, false, 0));
  });
}
