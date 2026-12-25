import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations_en.dart';
import 'package:tildeck/platform/background_connections.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('tildeck/background');
  final t = AppLocalizationsEn();
  late List<MethodCall> calls;
  var started = true;

  setUp(() {
    calls = [];
    started = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return started;
    });
  });

  test('shows what is open once, and hides when nothing is', () async {
    final background = BackgroundConnections(supported: true);
    await background.update(t, sessions: const [], forwards: 0);
    expect(calls, isEmpty);

    await background.update(t, sessions: const ['web'], forwards: 1);
    await background.update(t, sessions: const ['web'], forwards: 1);
    expect(calls.single.method, 'show');
    expect((calls.single.arguments as Map)['title'], '2 connections are open');
    expect((calls.single.arguments as Map)['text'], 'web');

    await background.update(t, sessions: const [], forwards: 0);
    expect(calls.last.method, 'hide');
  });

  test('a start the system refused is tried again', () async {
    final background = BackgroundConnections(supported: true);
    started = false;
    await background.update(t, sessions: const ['web'], forwards: 0);
    started = true;
    await background.update(t, sessions: const ['web'], forwards: 0);
    expect(calls, hasLength(2));
  });

  test('a session that begins to wait in the background is told once, and no longer once it is answered', () async {
    final background = BackgroundConnections(supported: true);
    Future<void> tell(Map<String, String> sessions, {bool inFront = false}) =>
        background.tellWaiting(t, sessions, inFront: inFront);
    await tell({'a': 'web'}, inFront: true);
    await tell({'a': 'web'});
    expect(calls, isEmpty, reason: 'the user saw it before leaving');
    await tell({'a': 'web', 'b': 'db'});
    await tell({'a': 'web', 'b': 'db'});
    expect(calls.single.method, 'waiting');
    expect(calls.single.arguments, containsPair('text', 'db'));
    await tell({'a': 'web'});
    expect(calls.last.method, 'stopWaiting');
    await tell({'a': 'web', 'b': 'db'});
    await tell({'a': 'web', 'b': 'db'}, inFront: true);
    expect([for (final call in calls.skip(2)) call.method], ['waiting', 'stopWaiting']);
  });

  test('the notification says what was tapped', () async {
    final asked = <Object>[];
    final background = BackgroundConnections(supported: true)
      ..listen(onDisconnectAll: () => asked.add('disconnect'), onOpen: ({required waiting}) => asked.add(waiting));
    for (final call in const [MethodCall('open', 'open'), MethodCall('open', 'waiting'), MethodCall('disconnectAll')]) {
      await messenger.handlePlatformMessage('tildeck/background', channel.codec.encodeMethodCall(call), (_) {});
    }
    expect(asked, [false, true, 'disconnect']);
    background.stopListening();
  });

  test('does nothing where the app keeps running anyway', () async {
    await BackgroundConnections(supported: false).update(t, sessions: const ['web'], forwards: 0);
    expect(calls, isEmpty);
  });
}
