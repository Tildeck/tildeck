import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/document_store.dart';
import 'package:tildeck/platform/background_connections.dart';
import 'package:tildeck/platform/host_shortcuts.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'android_keyboard.dart';
import 'golden_test.dart' show loadFonts;
import 'shell_harness.dart';
import 'test_secrets.dart';

const _documents = MethodChannel('tildeck/documents');
const _background = MethodChannel('tildeck/background');
const _shortcuts = MethodChannel('tildeck/shortcuts');

void main() {
  setUpAll(loadFonts);

  Future<void> receive(Shell shell, MethodChannel channel, MethodCall call) async {
    await shell.tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(call),
      (_) {},
    );
    await shell.settle();
  }

  Future<void> open(Shell shell, String host) async {
    await shell.tap('placeHosts');
    await shell.tap('host-$host');
  }

  group('text shared from another app', () {
    var waiting = <Map<String, Object?>?>[];

    setUp(() {
      waiting = [];
      sharingSupported = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_documents, (
        call,
      ) async {
        if (call.method != 'takeShared') return null;
        final shared = waiting;
        waiting = [];
        return shared;
      });
    });
    tearDown(() {
      sharingSupported = Platform.isAndroid;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_documents, null);
    });

    Future<void> share(Shell shell, String? text) {
      waiting.add({'files': const <Object?>[], 'text': text});
      return receive(shell, _documents, const MethodCall('shared'));
    }

    testWidgets('goes to the terminal that is chosen, without Enter', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await shell.back();
      await open(shell, 'beta');
      await share(shell, 'uptime');
      expect(find.text('Send to which terminal?'), findsOneWidget);
      expect(find.text('uptime'), findsOneWidget);
      await shell.tap('shareTo-0');
      expect(shell.connector.last('alpha.test').typed, endsWith('uptime'));
      expect(shell.connector.last('beta.test').typed, isNot(contains('uptime')));
    });

    testWidgets('waits for the unlock, and is asked about again when the vault locked meanwhile', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await shell.lock();
      await share(shell, 'uptime');
      expect(shell.shows('sharedWhat'), isFalse);
      await shell.unlock();
      expect(shell.shows('sharedWhat'), isTrue);
      await shell.lock();
      expect(shell.shows('sharedWhat'), isFalse);
      await shell.unlock();
      await shell.tap('shareTo-0');
      expect(shell.connector.last('alpha.test').typed, endsWith('uptime'));
    });

    testWidgets('twice before the unlock is asked about one after the other, in order', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      String asked() => tester.widget<Text>(shell.key('sharedWhat')).data!;
      await shell.lock();
      await share(shell, 'first');
      await share(shell, 'second');
      await shell.unlock();
      expect(asked(), 'first');
      await share(shell, 'third');
      expect(asked(), 'first');
      await shell.lock();
      await shell.unlock();
      expect(asked(), 'first');
      for (final next in ['second', 'third']) {
        await shell.tap('shareTo-0');
        expect(asked(), next);
      }
      await shell.back();
      expect(shell.shows('sharedWhat'), isFalse);
      expect(shell.connector.last('alpha.test').typed, endsWith('firstsecond'));
    });

    testWidgets('of several lines is asked about again when the vault locks before the answer', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await share(shell, 'first\nlast');
      await shell.tap('shareTo-0');
      expect(shell.shows('confirmLines'), isTrue);
      await shell.lock();
      await shell.unlock();
      await shell.tap('shareTo-0');
      await shell.tap('confirmLines');
      expect(shell.connector.last('alpha.test').typed, endsWith('first\rlast'));
    });

    testWidgets('never presses Enter, and reaches only the chosen terminal while typing goes to all', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await shell.back();
      await open(shell, 'beta');
      await shell.tap('sessionMenu');
      await shell.tap('broadcast');
      await shell.tap('chooseTerminal-0');
      await shell.tap('useChosenTerminals');
      expect(shell.shows('broadcastOff'), isTrue);
      await share(shell, 'reboot\x0f\r\n');
      await shell.tap('shareTo-0');
      expect(shell.connector.last('alpha.test').typed, endsWith('reboot'));
      expect(shell.connector.last('beta.test').typed, isNot(contains('reboot')));
      await share(shell, 'first\nlast\n\n');
      await shell.tap('shareTo-0');
      await shell.tap('confirmLines');
      expect(shell.connector.last('alpha.test').typed, endsWith('first\rlast'));
    });

    testWidgets('of several lines asks first also where a paste arrives as one', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      final alpha = shell.connector.last('alpha.test')..send('\x1b[?2004h');
      await shell.settle();
      await share(shell, 'first\nlast');
      await shell.tap('shareTo-0');
      expect(alpha.typed, isNot(contains('first')));
      expect(find.text('Paste 2 lines?'), findsOneWidget);
      expect(find.textContaining('runs as soon as it arrives'), findsNothing);
      await shell.tap('confirmLines');
      expect(alpha.typed, endsWith('\x1b[200~first\rlast\x1b[201~'));
    });

    testWidgets('that holds nothing a terminal can take says so', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      for (final nothing in [null, ' \n']) {
        await share(shell, nothing);
        expect(shell.shows('sharedWhat'), isFalse);
        expect(find.byType(SnackBar), findsOneWidget);
        ScaffoldMessenger.of(tester.element(find.byType(SnackBar))).removeCurrentSnackBar();
        await shell.settle();
      }
    });

    testWidgets('is asked about also when what was shared before it can no longer be read', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await shell.lock();
      waiting.add(null);
      await share(shell, 'uptime');
      await shell.unlock();
      expect(shell.shows('sharedWhat'), isTrue);
      expect(find.textContaining('This device refused'), findsOneWidget);
    });

    testWidgets('that can no longer be read says so', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _documents,
        (_) => throw PlatformException(code: 'access'),
      );
      await receive(shell, _documents, const MethodCall('shared'));
      expect(find.textContaining('This device refused'), findsOneWidget);
    });

    testWidgets('is not offered to a telnet host, where a question for a password would get it', (tester) async {
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        hosts: [
          telnetHost('alpha'),
          const HostEntry(id: 'web', name: 'web', host: 'web.test', username: 'ops'),
        ],
      );
      await share(shell, 'uptime');
      expect((shell.shows('shareToHost-web'), shell.shows('shareToHost-alpha')), (true, false));
    });

    testWidgets('goes over SSH to a host that opens with telnet', (tester) async {
      final connector = _LateFailure()..answer.complete();
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: connector,
        hosts: [
          HostEntry(
            id: 'web',
            name: 'web',
            host: 'web.test',
            username: 'ops',
            password: testSecret(),
            telnet: const TelnetAccess(),
            opensWithTelnet: true,
          ),
        ],
      );
      await share(shell, 'uptime');
      await shell.tap('shareToHost-web');
      expect(connector.targets, ['web.test']);
      expect(connector.opened, isEmpty);
    });

    testWidgets('does not follow a host that became another server after its connection failed', (tester) async {
      HostEntry web(ConnectionProtocol protocol) => HostEntry(
        id: 'web',
        name: 'web',
        host: 'web.test',
        port: 2323,
        username: 'ops',
        password: testSecret(),
        protocol: protocol,
      );
      final connector = _LateFailure()..answer.complete();
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: connector,
        hosts: [web(ConnectionProtocol.ssh)],
      );
      await share(shell, 'uptime');
      await shell.tap('shareToHost-web');
      expect(connector.targets, ['web.test']);
      await tester.runAsync(() => shell.vault.put(web(ConnectionProtocol.telnet)));
      await shell.tap('reconnectNow');
      final telnet = connector.last('web.test')..send('login: ');
      await shell.settle();
      expect(shell.terminalText('web'), contains('login:'));
      expect(telnet.typed, isNot(contains('uptime')));
    });

    testWidgets('says what to do when there is no host', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740), hosts: const []);
      await share(shell, 'uptime');
      expect(find.textContaining('No saved host can take this.'), findsOneWidget);
    });
  });

  testWidgets('files dropped on what covers a terminal do not reach it', (tester) async {
    final shell = await Shell.start(tester);
    await shell.tap('host-alpha');
    Future<void> drop() async {
      const channel = MethodChannel('desktop_drop');
      for (final call in const [
        MethodCall('entered', [640.0, 400.0]),
        MethodCall('updated', [640.0, 400.0]),
        MethodCall('performOperation', ['/tmp/a.txt']),
      ]) {
        await receive(shell, channel, call);
      }
    }

    await shell.tap('openPalette');
    await drop();
    expect(find.byType(SnackBar), findsNothing);
    await shell.back();
    await drop();
    expect(find.textContaining('This terminal cannot take files.'), findsOneWidget);
  });

  testWidgets('a link that arrives as the vault locks is kept for the unlock', (tester) async {
    final shell = await Shell.start(tester, size: const Size(360, 740));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      const JSONMethodCodec().encodeMethodCall(
        const MethodCall('pushRouteInformation', {'location': 'telnet://new.test:2323'}),
      ),
      (_) {},
    );
    await shell.settle();
    expect(shell.shows('host'), isTrue);
    await shell.lock();
    await shell.settle(30);
    expect(shell.shows('host'), isFalse);
    await shell.unlock();
    expect(shell.shows('host'), isTrue);
  });

  group('a home screen shortcut', () {
    String? opened;

    setUp(() {
      opened = null;
      hostShortcutsSupported = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_shortcuts, (
        call,
      ) async {
        if (call.method != 'takeOpened') return null;
        final id = opened;
        opened = null;
        return id;
      });
    });
    tearDown(() {
      hostShortcutsSupported = Platform.isAndroid;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_shortcuts, null);
    });

    void leave(Shell shell) {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        shell.tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    Future<void> comeBack(Shell shell, {String? through}) async {
      opened = through;
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        shell.tester.binding.handleAppLifecycleStateChanged(state);
      }
      await shell.settle();
    }

    int connections(Shell shell, String host) => shell.connector.opened['$host.test']?.length ?? 0;

    testWidgets('that started the app connects to its host', (tester) async {
      opened = 'beta';
      final shell = await Shell.start(tester, size: const Size(360, 740));
      expect(shell.connector.opened.keys, ['beta.test']);
      expect(connections(shell, 'beta'), 1);
    });

    testWidgets('connects once when the app comes back, and not again at the next return', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await shell.tap('placeSettings');
      leave(shell);
      await comeBack(shell, through: 'alpha');
      expect(connections(shell, 'alpha'), 1);
      expect(shell.shows('placeSettings'), isFalse, reason: 'the session fills the screen');
      leave(shell);
      await comeBack(shell);
      expect(connections(shell, 'alpha'), 1);
    });

    testWidgets('waits for the unlock and then connects once', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await shell.lock();
      leave(shell);
      await comeBack(shell, through: 'gamma');
      expect(shell.connector.opened, isEmpty);
      leave(shell);
      await comeBack(shell, through: 'alpha');
      expect(shell.connector.opened, isEmpty);
      await shell.unlock();
      expect(shell.connector.opened.keys, ['alpha.test']);
      expect(connections(shell, 'alpha'), 1);
    });

    testWidgets('waits for the unlock when the vault locks at the moment the app returns', (tester) async {
      var away = Duration.zero;
      await withClock(Clock(() => DateTime.utc(2026, 7).add(away)), () async {
        final shell = await Shell.start(tester, size: const Size(360, 740));
        await shell.tap('placeHosts');
        leave(shell);
        away = const Duration(hours: 13);
        await comeBack(shell, through: 'alpha');
        expect(shell.vault.status, VaultStatus.locked);
        expect(shell.connector.opened, isEmpty);
        await shell.unlock();
        expect(connections(shell, 'alpha'), 1);
      });
    });

    testWidgets('is kept when the vault locks while the app asks for it', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      final answer = Completer<String?>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_shortcuts, (_) => answer.future);
      leave(shell);
      await comeBack(shell);
      await shell.lock();
      answer.complete('alpha');
      await shell.settle();
      expect(shell.connector.opened, isEmpty);
      await shell.unlock();
      expect(connections(shell, 'alpha'), 1);
    });

    testWidgets('counts alone when it is the last of several before the unlock', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      final answer = Completer<String?>();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_shortcuts, (_) => answer.future);
      leave(shell);
      await comeBack(shell);
      await shell.lock();
      answer.complete('gamma');
      await shell.settle();
      messenger.setMockMethodCallHandler(_shortcuts, (_) async => 'alpha');
      leave(shell);
      await comeBack(shell);
      messenger.setMockMethodCallHandler(_shortcuts, (_) async => null);
      await shell.unlock();
      expect(shell.connector.opened.keys, ['alpha.test']);
      expect(connections(shell, 'alpha'), 1);
    });

    testWidgets('of a host that is gone says so and connects to nothing', (tester) async {
      opened = 'deleted';
      final shell = await Shell.start(tester, size: const Size(360, 740));
      expect(shell.connector.opened, isEmpty);
      expect(find.textContaining('The host of this shortcut is not in your vault.'), findsOneWidget);
    });
  });

  group('the notification', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      backgroundConnectionsSupported = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_background, (
        call,
      ) async {
        calls.add(call);
        return true;
      });
    });
    tearDown(() {
      backgroundConnectionsSupported = Platform.isAndroid;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_background, null);
    });

    testWidgets('opens the only session, and the connections when there are several', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await shell.back();
      expect(shell.shows('placeConnections'), isTrue);
      await receive(shell, _background, const MethodCall('open', 'open'));
      expect(shell.shows('placeConnections'), isFalse, reason: 'the session fills the screen');
      await shell.back();
      await open(shell, 'beta');
      await receive(shell, _background, const MethodCall('open', 'open'));
      expect(shell.shows('connection-0'), isTrue);
      expect(shell.shows('connection-1'), isTrue);
    });

    for (final (how, stop) in <(String, Future<void> Function(Shell))>[
      ('Disconnect all', (shell) => receive(shell, _background, const MethodCall('disconnectAll'))),
      ('an erased vault', (shell) => shell.tester.runAsync(shell.vault.erase)),
      ('quitting', (shell) => shell.tester.binding.handleRequestAppExit()),
    ]) {
      testWidgets('ends with $how, and the rules that wait for another one never start', (tester) async {
        final connector = _LateFailure();
        final shell = await Shell.start(
          tester,
          size: const Size(360, 740),
          hosts: [
            for (final id in ['h1', 'h2'])
              HostEntry(id: id, name: id, host: '$id.test', username: 'ops', password: testSecret()),
          ],
          rules: [
            for (final id in ['h1', 'h2'])
              PortForwardEntry(
                id: 'rule-$id',
                name: id,
                hostId: 'h1',
                bindPort: 5433,
                destHost: 'db',
                destPort: 5432,
                autoStart: true,
              ),
          ],
          connector: connector,
          device: const DeviceSettings(confirmClose: false),
        );
        expect(connector.targets, ['h1.test']);
        await stop(shell);
        await shell.settle();
        connector.answer.complete();
        await shell.settle();
        expect(connector.targets, ['h1.test']);
        expect(calls.last.method, 'hide');
      });
    }

    for (final (what, start) in [('a workspace', 'workspace-w'), ('a folder', 'openFolder-Ops')]) {
      testWidgets('ends with Disconnect all also the hosts of $what that wait behind a question', (tester) async {
        final shell = await Shell.start(
          tester,
          size: const Size(360, 740),
          hosts: [
            for (final host in [
              telnetHost('alpha'),
              const HostEntry(id: 'nas', name: 'nas', host: 'nas.test', username: 'ops'),
              telnetHost('omega'),
            ])
              host.copyWith(group: 'Ops'),
          ],
        );
        await tester.runAsync(
          () => shell.vault.put(const WorkspaceEntry(id: 'w', name: 'Morning', hostIds: ['alpha', 'nas', 'omega'])),
        );
        await shell.settle();
        await shell.tap(start);
        expect(shell.connector.opened.keys, ['alpha.test']);
        expect(shell.shows('signInConnect'), isTrue);
        await receive(shell, _background, const MethodCall('disconnectAll'));
        await shell.back();
        expect(shell.shows('signInConnect'), isFalse);
        expect(shell.connector.opened.keys, ['alpha.test']);
      });
    }

    testWidgets('of a session that waits for a password is raised in the background, and opens it', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await open(shell, 'alpha');
      await shell.back();
      await open(shell, 'beta');
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await shell.settle();
      expect([for (final call in calls) call.method], isNot(contains('waiting')));
      shell.connector.last('alpha.test').send('Password: ');
      await shell.settle();
      expect(calls.last.method, 'waiting');
      expect(calls.last.arguments, containsPair('text', 'alpha'));
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await receive(shell, _background, const MethodCall('open', 'waiting'));
      expect(calls.last.method, 'stopWaiting');
      await typeWithKeyboard(shell.tester, 'x');
      await shell.settle();
      expect(shell.connector.last('alpha.test').typed, contains('x'));
    });
  });
}

class _LateFailure extends FakeConnector {
  final targets = <String>[];
  final answer = Completer<void>();

  @override
  Future<SSHClient> connect(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
    bool askUser = true,
  }) async {
    targets.add(target.host);
    await answer.future;
    throw const ConnectException(ConnectProblem.unreachable);
  }
}
