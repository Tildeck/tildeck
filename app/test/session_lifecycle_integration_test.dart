import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/material.dart' show AlertDialog, Size, ValueKey;
import 'package:flutter/services.dart' show MethodCall, MethodChannel, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/platform/background_connections.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/file_browser.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/shared_connection.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_files.dart' show FakeLocalStore;
import 'fake_line.dart' show screenOf;
import 'own_vault_support.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';
import 'waits.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;

class Prompts {
  Prompts([this.answer]);
  final Future<bool>? answer;
  final statuses = <HostKeyStatus>[];

  Future<bool> call({
    required ConnectionTarget target,
    required KnownHost presented,
    required HostKeyStatus status,
    KnownHost? previous,
  }) async {
    statuses.add(status);
    return await (answer ?? Future.value(true));
  }
}

class RecordingConnector extends SshConnector {
  RecordingConnector({required super.knownHosts});
  final clients = <SSHClient>[];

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
  }) => super.connect(
    target,
    promptHostKey: promptHostKey,
    askLogin: askLogin,
    askToSign: askToSign,
    onClient: (client) {
      clients.add(client);
      onClient?.call(client);
    },
    onBanner: onBanner,
    log: log,
    askUser: askUser,
  );
}

Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('the condition was not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

HostEntry server() => HostEntry(
  id: 'server',
  name: 'Server',
  host: host!,
  port: port,
  username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
  password: env['TILDECK_TEST_SSH_PASSWORD'],
);

List<MethodCall> recordBackground(WidgetTester tester) {
  backgroundConnectionsSupported = true;
  addTearDown(() => backgroundConnectionsSupported = Platform.isAndroid);
  const channel = MethodChannel('tildeck/background');
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    return true;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
  return calls;
}

class TargetsConnector extends SshConnector {
  TargetsConnector() : super(knownHosts: MemoryKnownHosts());

  final targets = <ConnectionTarget>[];
  var refusals = 0;
  var outages = 0;
  final refusedPasswords = <String>{};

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
  }) {
    targets.add(target);
    if (refusals > 0) {
      refusals--;
      throw const ConnectException(ConnectProblem.authFailed);
    }
    if (outages > 0) {
      outages--;
      throw const ConnectException(ConnectProblem.unreachable);
    }
    if (refusedPasswords.contains(target.password) && !refusedPasswords.contains(target.jump?.password)) {
      throw const ConnectException(ConnectProblem.authFailed);
    }
    return super.connect(
      target,
      promptHostKey: promptHostKey,
      askLogin: askLogin,
      askToSign: askToSign,
      onClient: onClient,
      onBanner: onBanner,
      log: log,
      askUser: askUser,
    );
  }
}

class Relay {
  Relay._(this._listening);

  final ServerSocket _listening;
  final _open = <Socket>{};
  var accepted = 0;
  var silent = false;

  int get ownPort => _listening.port;

  static Future<Relay> start() async {
    final relay = Relay._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    relay._listening.listen((near) async {
      relay.accepted++;
      final far = await Socket.connect(host!, port);
      for (final (from, to) in [(near, far), (far, near)]) {
        relay._open.add(from);
        from.done.ignore();
        from.listen((data) => relay.silent ? null : to.add(data), onDone: to.destroy, onError: (_) => to.destroy());
      }
    });
    return relay;
  }

  void drop() {
    for (final socket in _open) {
      socket.destroy();
    }
    _open.clear();
  }

  Future<void> close() async {
    await _listening.close();
    drop();
  }
}

const dropConnection = r'kill -9 $PPID';

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('sessions', skip: skip, () {
    late Directory dir;
    late PersonalVault vault;
    late String secret;
    late VaultKnownHosts knownHosts;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tildeck-sessions');
      secret = testSecret();
      vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await vault.load();
      await vault.create(secret);
      knownHosts = VaultKnownHosts(vault);
    });
    tearDown(() async {
      await vault.flush();
      await dir.delete(recursive: true);
    });

    TerminalSession open(SshConnector connector, Prompts prompts, {String? startupCommand}) {
      final session = TerminalSession(
        ConnectionTarget(
          host: host!,
          port: port,
          username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
          password: env['TILDECK_TEST_SSH_PASSWORD'],
          startupCommand: startupCommand,
        ),
      )..vault = vault;
      session.terminal.resize(100, 30);
      unawaited(session.start(connector, prompts.call));
      return session;
    }

    test('a server that goes away while the vault is locked gets its session back, without a question', () async {
      final prompts = Prompts();
      final session = open(SshConnector(knownHosts: knownHosts), prompts);
      addTearDown(session.dispose);
      await until(() => session.state == SessionState.connected);
      session.run('echo kept-\$((40 + 2))');
      await until(() => screenOf(session).contains('kept-42'));
      expect(prompts.statuses, [HostKeyStatus.unknown]);

      vault.lock();
      session.run(dropConnection);
      await until(() => session.reconnecting);
      expect(session.problem, ConnectProblem.disconnected);
      await until(() => session.state == SessionState.connected);
      expect(screenOf(session), contains('kept-42'));
      expect(prompts.statuses, hasLength(1));
    });

    Future<(Relay, TerminalSession)> openThroughRelay({Duration timeout = const Duration(seconds: 15)}) async {
      final relay = await Relay.start();
      addTearDown(relay.close);
      final session = TerminalSession(
        ConnectionTarget(
          host: '127.0.0.1',
          port: relay.ownPort,
          username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
          password: env['TILDECK_TEST_SSH_PASSWORD'],
        ),
      )..vault = vault;
      addTearDown(session.dispose);
      unawaited(session.start(SshConnector(knownHosts: knownHosts, timeout: timeout), Prompts().call));
      await until(() => session.state == SessionState.connected);
      return (relay, session);
    }

    bool reached(TerminalSession session, LogStep step) =>
        session.state == SessionState.connecting && session.connectionLog.entries.any((entry) => entry.step == step);

    test('a sign-in that the server leaves unanswered is not sent again and again', () async {
      final (relay, session) = await openThroughRelay(timeout: const Duration(seconds: 3));
      session.addListener(() {
        final log = session.connectionLog;
        log.addListener(() => relay.silent = relay.silent || reached(session, LogStep.trySavedPassword));
      });
      relay.drop();
      await until(() => session.problem == ConnectProblem.timeout);
      expect(session.reconnecting, isFalse);
    });

    test('a question that waits for the unlock until the server gives up is not left to a new connection', () async {
      final (relay, session) = await openThroughRelay();
      await vault.putAll(const [], deleting: [vault.knownHosts.single.id]);
      vault.lock();
      relay.drop();
      await until(() => reached(session, LogStep.hostKeyAsked));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      relay.drop();
      await until(() => session.state == SessionState.closed);
      expect((session.problem == null, session.reconnecting), (false, false));
    });

    test('while the vault is locked, a changed server key is refused', () async {
      final prompts = Prompts();
      final session = open(SshConnector(knownHosts: knownHosts), prompts);
      addTearDown(session.dispose);
      await until(() => session.state == SessionState.connected);
      final trusted = vault.knownHosts.single;
      await knownHosts.trustOwn(
        trusted.host,
        trusted.port,
        KnownHost(type: trusted.keyType, fingerprint: 'SHA256:${'A' * 43}'),
      );
      vault.lock();
      await session.reconnect();
      expect((session.state, session.problem), (SessionState.closed, ConnectProblem.hostKeyRejected));
      expect(prompts.statuses, hasLength(1));
    });

    test('an unknown server waits for the unlock before it asks', () async {
      final prompts = Prompts();
      vault.lock();
      final session = open(SshConnector(knownHosts: knownHosts), prompts);
      addTearDown(session.dispose);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect((session.state, prompts.statuses.length, session.waitsForUser), (SessionState.connecting, 0, false));
      await vault.unlock(secret);
      await until(() => session.state == SessionState.connected);
      expect(prompts.statuses, [HostKeyStatus.unknown]);
      expect(vault.knownHosts, hasLength(1));
    });

    test('a session closed while it connects ends the connection and never runs its startup command', () async {
      final answer = Completer<bool>();
      final prompts = Prompts(answer.future);
      final connector = RecordingConnector(knownHosts: knownHosts);
      final session = open(connector, prompts, startupCommand: 'echo ran');
      await until(() => prompts.statuses.isNotEmpty);
      session.dispose();
      expect(connector.clients.single.isClosed, isTrue);
      answer.complete(true);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(connector.clients, hasLength(1));
      expect(screenOf(session).trim(), isEmpty);
      expect(session.state, SessionState.closed);
    });

    test('files opened from a terminal keep the connection until they close too', () async {
      final connector = RecordingConnector(knownHosts: knownHosts);
      final session = open(connector, Prompts());
      await until(() => session.state == SessionState.connected);
      final files = FileBrowser(() => openSftpOn(session.client!));
      await files.start();
      expect(files.path, startsWith('/'));
      session.run('exit');
      await until(() => session.state == SessionState.closed);
      expect(session.problem, isNull);
      await files.refresh();
      expect(files.problem, isNull);
      session.dispose();
      await files.refresh();
      expect(files.problem, isNull);
      files.dispose();
      expect(connector.clients.single.isClosed, isTrue);
    });

    test('a reconnection takes the credentials it is given', () async {
      final session = open(SshConnector(knownHosts: knownHosts), Prompts());
      addTearDown(session.dispose);
      await until(() => session.state == SessionState.connected);
      final right = session.target;
      await session.reconnect(right.signingInWith(LoginDetails(username: right.username, password: testSecret())));
      expect((session.state, session.problem), (SessionState.closed, ConnectProblem.authFailed));
      expect(session.reconnecting, isFalse);
      unawaited(session.reconnect(right));
      await until(() => session.state == SessionState.connected);
    });

    testWidgets('a working forward asks to show notifications, once for all that opens', (tester) async {
      final calls = recordBackground(tester);
      Iterable<String> methods() => calls.map((call) => call.method);
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        hosts: [server()],
      );
      final bindPort = (await tester.runAsync(() async {
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final free = socket.port;
        await socket.close();
        await shell.vault.put(
          PortForwardEntry(id: 'f1', name: 'db', hostId: 'server', bindPort: free, destHost: 'localhost', destPort: 1),
        );
        return free;
      }))!;
      await shell.openFromMenu('forwards');
      await shell.tap('forwardSwitch-db');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      expect(methods(), isNot(contains('askForNotifications')));
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(
        () => find.textContaining('Listening on 127.0.0.1:$bindPort').evaluate().isNotEmpty,
        'the forward',
      );
      await shell.settle();
      expect(methods().where((method) => method == 'askForNotifications'), hasLength(1));

      await shell.back();
      await shell.tap('host-server');
      await shell.until(() => shell.shows('openFiles'), 'the terminal');
      expect(methods().where((method) => method == 'askForNotifications'), hasLength(1));
      tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.disconnect();
      await shell.back();
      await shell.tap('placeConnections');
      await shell.tap('stopForward-db');
      await shell.until(() => calls.last.method == 'hide', 'the notification to go');
    });

    testWidgets('files over a terminal count as one connection, and alone they keep it', (tester) async {
      final calls = recordBackground(tester);
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        hosts: [server()],
      );
      Object? title() => (calls.last.arguments as Map?)?['title'];
      await shell.tap('host-server');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => shell.shows('openFiles'), 'the terminal');
      final session = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
      await shell.tap('openFiles');
      await shell.until(() => find.text('/config').evaluate().isNotEmpty, 'the files');
      expect(title(), '1 connection is open');
      session.run('exit');
      await shell.until(() => session.state == SessionState.closed, 'the terminal to end');
      await shell.settle();
      expect(title(), '1 connection is open', reason: 'the files still use it');
      await shell.tap('sessionMenu');
      await shell.tap('tabClose');
      await shell.until(() => calls.last.method == 'hide', 'the notification to go');
    });

    testWidgets('on a phone Back ends a selection or a filter of files, and only then leaves them', (tester) async {
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        hosts: [server()],
      );
      await shell.tap('host-server');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => shell.shows('openFiles'), 'the terminal');
      await shell.tap('openFiles');
      await shell.until(() => find.text('/config').evaluate().isNotEmpty, 'the files');
      await shell.settle();
      await shell.tap('filesView');
      await shell.tap('filesShowHidden');

      final first = find.byWidgetPredicate(
        (widget) => widget.key is ValueKey && '${(widget.key! as ValueKey).value}'.startsWith('entry-'),
      );
      await tester.longPress(first.first);
      await shell.settle();
      expect(shell.shows('selectionCount'), isTrue);
      await shell.back();
      expect(shell.shows('selectionCount'), isFalse);
      expect(shell.shows('filesView'), isTrue, reason: 'still in the files');

      await shell.tap('filesStartFilter');
      expect(shell.shows('filesFilter'), isTrue);
      await shell.back();
      expect(shell.shows('filesFilter'), isFalse);
      expect(shell.shows('filesView'), isTrue);

      await shell.back();
      expect(shell.shows('host-server'), isTrue);
    });

    testWidgets('a host key trusted after Disconnect all is not kept', (tester) async {
      recordBackground(tester);
      final known = MemoryKnownHosts();
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: SshConnector(knownHosts: known),
        hosts: [server()],
      );
      await shell.tap('hostMenu-server');
      await shell.tap('hostFiles');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'tildeck/background',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('disconnectAll')),
        (_) {},
      );
      await shell.settle();
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => shell.shows('filesRetry'), 'the files to give up');
      expect(await known.lookupOwn(host!, port), isNull);
    });

    testWidgets('files on a phone outlive the terminal and the lock, and come back after a drop', (tester) async {
      final connector = RecordingConnector(knownHosts: MemoryKnownHosts());
      final shell = await Shell.start(tester, size: const Size(360, 740), connector: connector, hosts: [server()]);
      await shell.tap('host-server');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => shell.shows('openFiles'), 'the terminal');
      final session = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
      await shell.tap('openFiles');
      final folder = find.text('/config');
      await shell.until(() => folder.evaluate().isNotEmpty, 'the files');

      await shell.tap('openTerminal');
      expect(tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session, session);
      await shell.tap('openFiles');
      expect(folder, findsOneWidget, reason: 'the same files, not another session');
      expect(find.descendant(of: shell.key('sessionCount'), matching: find.text('2')), findsOneWidget);
      await shell.lock();
      expect(folder, findsNothing);
      await shell.unlock();
      expect(folder, findsOneWidget);

      expect(connector.clients, hasLength(1));
      session.run(dropConnection);
      await shell.until(() => shell.shows('filesReconnect'), 'the drop to show');
      expect(folder, findsOneWidget);
      await shell.until(() => !shell.shows('filesReconnect') && folder.evaluate().isNotEmpty, 'the files again');
      await shell.until(() => session.state == SessionState.connected, 'the terminal again');
      await shell.settle();
      expect(connector.clients, hasLength(2), reason: 'the terminal and its files come back on one connection');
      session.disconnect();
      await shell.settle();
    });

    testWidgets('files on their own connection come back after a drop while the vault is locked, without a question', (
      tester,
    ) async {
      final connector = RecordingConnector(knownHosts: MemoryKnownHosts());
      final shell = await Shell.start(tester, size: const Size(360, 740), connector: connector, hosts: [server()]);
      await shell.tap('hostMenu-server');
      await shell.tap('hostFiles');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      final folder = find.text('/config');
      await shell.until(() => folder.evaluate().isNotEmpty, 'the files');

      await shell.lock();
      connector.clients.single.close();
      await shell.until(() => connector.clients.length == 2, 'another connection');
      await shell.settle(30);
      await shell.unlock();
      expect(folder, findsOneWidget);
      expect(shell.shows('filesProblem'), isFalse);
      expect(shell.shows('trustHostKey'), isFalse);
      await shell.tap('sessionMenu');
      await shell.tap('tabClose');
    });

    Future<(Relay, Relay)> relays(WidgetTester tester) async {
      final both = (await tester.runAsync(() async => (await Relay.start(), await Relay.start())))!;
      addTearDown(() => tester.runAsync(() => Future.wait([both.$1.close(), both.$2.close()])));
      return both;
    }

    FileBrowser browserIn(WidgetTester tester) => tester.widget<FilesPage>(find.byType(FilesPage)).browser;

    testWidgets('files of a terminal and their transfers stay with the server they opened, also when its host moves', (
      tester,
    ) async {
      final (first, second) = await relays(tester);
      final host = server().copyWith(host: '127.0.0.1', port: first.ownPort);
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        hosts: [host],
      );
      await shell.tap('host-server');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => shell.shows('openFiles'), 'the terminal');
      final session = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
      await shell.tap('openFiles');
      final folder = find.text('/config');
      await shell.until(() => folder.evaluate().isNotEmpty, 'the files');
      final browser = browserIn(tester);

      final name = 'moved-${DateTime.now().microsecondsSinceEpoch}.log';
      final text = 'a line of a long file\n' * 100;
      final here = FakeLocalStore({'/me/$name': text})..readsWaitFor = Completer();
      final transfer = TransferCenter.instance
          .copy([here.entries['/me/$name']!], from: here, to: browser.store, folder: '/tmp')
          .single;
      addTearDown(() => TransferCenter.instance.cancelAll());
      await shell.until(() => transfer.state == TransferState.running && transfer.halfWritten == null, 'the upload');

      await tester.untilDone(() => shell.vault.put(host.copyWith(port: second.ownPort)), 'the host to be saved');
      await shell.tap('openTerminal');
      await shell.tap('sessionMenu');
      await shell.tap('tabReconnect');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question of the other server');
      await tester.tap(shell.key('trustHostKey'));
      await shell.until(() => session.state == SessionState.connected, 'the terminal on the other server');
      expect((session.target.port, first.accepted, second.accepted), (second.ownPort, 1, 1));

      first.drop();
      await shell.until(() => transfer.state == TransferState.interrupted, 'the drop');
      here.readsWaitFor!.complete();
      here.readsWaitFor = null;
      await shell.until(() => transfer.state == TransferState.done, 'the upload to go on');
      expect((first.accepted, second.accepted), (2, 1), reason: 'the files went back to the server they opened');

      await shell.until(() => shell.shows('openFiles'), 'the terminal');
      await shell.tap('openFiles');
      await shell.until(() => folder.evaluate().isNotEmpty, 'the files of the other server');
      expect(browserIn(tester), isNot(browser));
      expect((first.accepted, second.accepted), (2, 1), reason: 'they share the connection of the terminal');
      var removed = false;
      unawaited(browser.store.removeFile('/tmp/$name').then((_) => removed = true));
      await shell.until(() => removed, 'the uploaded file to be removed');
      session.disconnect();
      browser.disconnect();
      await shell.settle();
    });

    testWidgets('files of a host without a saved sign-in never ask for one that they would not use', (tester) async {
      final (relay, _) = await relays(tester);
      final password = env['TILDECK_TEST_SSH_PASSWORD']!, user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
      final host = HostEntry(id: 'server', name: 'Server', host: '127.0.0.1', port: relay.ownPort, username: '');
      final connector = TargetsConnector();
      final shell = await Shell.start(tester, size: const Size(360, 740), connector: connector, hosts: [host]);
      await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(autoReconnect: false)));
      await shell.tap('hostMenu-server');
      await shell.tap('hostFiles');
      await shell.until(() => shell.shows('signInUsername'), 'the sign-in form');
      await tester.enterText(shell.key('signInUsername'), user);
      await tester.enterText(shell.key('askPassword'), password);
      await shell.tap('signInConnect');
      await shell.until(() => shell.shows('trustHostKey'), 'the host key question');
      await tester.tap(shell.key('trustHostKey'));
      final folder = find.text('/config');
      await shell.until(() => folder.evaluate().isNotEmpty, 'the files');

      Future<void> dropAndReconnect() async {
        relay.drop();
        await shell.until(() => shell.shows('filesReconnect'), 'the drop to show');
        await tester.tap(shell.key('filesReconnect'));
      }

      await dropAndReconnect();
      await shell.until(() => !shell.shows('filesReconnect') || shell.shows('askPassword'), 'the files again');
      expect(shell.shows('askPassword'), isFalse, reason: 'the sign-in that worked is used again');
      await shell.until(() => connector.targets.length == 2 && browserIn(tester).store.connected, 'the connection');

      connector.refusals = 1;
      await dropAndReconnect();
      await shell.until(() => connector.targets.length == 3 && shell.shows('filesReconnect'), 'the refusal to show');
      await tester.tap(shell.key('filesReconnect'));
      await shell.until(() => shell.shows('askPassword'), 'the sign-in form');
      expect(shell.shows('signInUsername'), isFalse, reason: 'the files stay those of the user they were opened for');
      expect(shell.shows('saveSignIn'), isFalse);
      await tester.enterText(shell.key('askPassword'), '$password ');
      await shell.tap('signInConnect');
      await shell.until(() => connector.targets.length == 4, 'the typed password to be used');
      expect((connector.targets.last.username, connector.targets.last.password), (user, '$password '));

      await tester.untilDone(
        () => shell.vault.put(host.copyWith(username: user, password: () => password)),
        'the host to be saved',
      );
      await shell.until(() => shell.shows('filesReconnect'), 'the refusal of the wrong password');
      await tester.tap(shell.key('filesReconnect'));
      await shell.until(() => browserIn(tester).store.connected, 'the connection with what the host saves now');
      expect((shell.shows('askPassword'), connector.targets.last.password), (false, password));
      browserIn(tester).disconnect();
      await shell.settle();
    });

    Future<void> openFilesOf(WidgetTester tester, Shell shell) async {
      await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(autoReconnect: false)));
      await shell.tap('hostMenu-server');
      await shell.tap('hostFiles');
    }

    Future<void> untilOpen(WidgetTester tester, Shell shell, String what) async {
      bool open() => browserIn(tester).store.connected && find.text('/config').evaluate().isNotEmpty;
      await shell.until(() => shell.shows('trustHostKey') || open(), what);
      if (shell.shows('trustHostKey')) await tester.tap(shell.key('trustHostKey'));
      await shell.until(open, what);
    }

    testWidgets('files whose saved password was refused ask for another, and go on with it', (tester) async {
      final (relay, _) = await relays(tester);
      final password = env['TILDECK_TEST_SSH_PASSWORD']!, wrong = testSecret(), wrongAgain = testSecret();
      final host = server().copyWith(host: '127.0.0.1', port: relay.ownPort, password: () => wrong);
      final connector = TargetsConnector()..refusedPasswords.addAll([wrong, wrongAgain]);
      final shell = await Shell.start(tester, size: const Size(360, 740), connector: connector, hosts: [host]);
      List<String?> tried() => [for (final target in connector.targets) target.password];
      await openFilesOf(tester, shell);
      await shell.until(() => shell.shows('filesRetry'), 'the refusal to show');
      await tester.tap(shell.key('filesRetry'));
      await shell.until(() => shell.shows('askPassword'), 'the sign-in form');
      expect(shell.shows('signInUsername'), isTrue, reason: 'nothing was opened yet, so another user is fine');
      await tester.enterText(shell.key('askPassword'), password);
      connector.outages = 1;
      await shell.tap('signInConnect');
      await shell.until(() => shell.shows('filesRetry'), 'the outage to show');
      await tester.tap(shell.key('filesRetry'));
      await untilOpen(tester, shell, 'the files');
      expect(tried(), [wrong, password, password], reason: 'the typed password is not asked for again');

      Future<void> dropAndReconnect() async {
        relay.drop();
        await shell.until(() => shell.shows('filesReconnect'), 'the drop to show');
        await tester.tap(shell.key('filesReconnect'));
      }

      await dropAndReconnect();
      await untilOpen(tester, shell, 'the files after a drop');
      await tester.untilDone(() => shell.vault.put(host.copyWith(password: () => wrongAgain)), 'the host to be saved');
      await dropAndReconnect();
      await shell.until(() => connector.targets.length == 5 && shell.shows('filesReconnect'), 'the second refusal');
      expect(tried().skip(3), [password, wrongAgain], reason: 'a password saved since is tried');
      await tester.tap(shell.key('filesReconnect'));
      await shell.until(() => shell.shows('askPassword'), 'the sign-in form');
      expect(shell.shows('signInUsername'), isFalse);
      browserIn(tester).disconnect();
      await tester.tap(find.text('Cancel'));
      await shell.settle();
    });

    testWidgets('files keep the password typed for the jump host while they ask for the one behind it', (tester) async {
      final (relay, _) = await relays(tester);
      final password = env['TILDECK_TEST_SSH_PASSWORD']!, atGate = testSecret(), atServer = testSecret();
      final connector = TargetsConnector()..refusedPasswords.addAll([atGate, atServer]);
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: connector,
        hosts: [
          server().copyWith(id: 'gate', name: 'Gate', host: '127.0.0.1', port: relay.ownPort, password: () => atGate),
          server().copyWith(host: '127.0.0.1', port: 2222, jumpHostIds: ['gate'], password: () => atServer),
        ],
      );
      final asked = <String>[];
      Future<void> signIn({bool cancel = false}) async {
        await shell.until(() => shell.shows('filesRetry'), 'the refusal to show');
        await tester.tap(shell.key('filesRetry'));
        await shell.until(() => shell.shows('askPassword'), 'the sign-in form');
        final form = find.byType(AlertDialog);
        asked.add(
          find.descendant(of: form, matching: find.textContaining(':${relay.ownPort}')).evaluate().isEmpty
              ? 'server'
              : 'gate',
        );
        await tester.enterText(shell.key('askPassword'), password);
        cancel ? await tester.tap(find.text('Cancel')) : await tester.tap(shell.key('signInConnect'));
        await shell.settle();
      }

      await openFilesOf(tester, shell);
      await signIn(cancel: true);
      await signIn();
      await signIn();
      expect(asked, ['gate', 'gate', 'server']);
      for (final hop in ['jump host', 'server']) {
        await shell.until(() => shell.shows('trustHostKey'), 'the host key question of the $hop');
        await tester.tap(shell.key('trustHostKey'));
        await shell.settle();
      }
      await untilOpen(tester, shell, 'the files');
      browserIn(tester).disconnect();
      await shell.settle();
    });

    testWidgets('files of a host that saves no password ask once for each try, also for the same password', (
      tester,
    ) async {
      final password = env['TILDECK_TEST_SSH_PASSWORD']!;
      final connector = TargetsConnector()..refusedPasswords.add(password);
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: connector,
        hosts: [server().copyWith(password: () => null)],
      );
      Future<void> typePassword() async {
        await shell.until(() => shell.shows('askPassword'), 'the sign-in form');
        await tester.enterText(shell.key('askPassword'), password);
        await shell.tap('signInConnect');
      }

      await openFilesOf(tester, shell);
      await typePassword();
      await shell.until(() => shell.shows('filesRetry'), 'the refusal to show');
      connector.refusedPasswords.clear();
      await tester.tap(shell.key('filesRetry'));
      await typePassword();
      expect(shell.shows('askPassword'), isFalse);
      await untilOpen(tester, shell, 'the files');
      browserIn(tester).disconnect();
      await shell.settle();
    });

    testWidgets('files of a host stay with the server they opened when its jump host changes', (tester) async {
      final (first, second) = await relays(tester);
      final gate = server().copyWith(id: 'gate', name: 'Gate', host: '127.0.0.1', port: first.ownPort);
      final inside = server().copyWith(host: '127.0.0.1', port: 2222, jumpHostIds: ['gate']);
      final shell = await Shell.start(
        tester,
        size: const Size(360, 740),
        connector: SshConnector(knownHosts: MemoryKnownHosts()),
        hosts: [gate, inside],
      );
      await shell.tap('hostMenu-server');
      await shell.tap('hostFiles');
      for (final hop in ['jump host', 'server']) {
        await shell.until(() => shell.shows('trustHostKey'), 'the host key question of the $hop');
        await tester.tap(shell.key('trustHostKey'));
        await shell.settle();
      }
      final folder = find.text('/config');
      await shell.until(() => folder.evaluate().isNotEmpty, 'the files');

      await tester.untilDone(() => shell.vault.put(gate.copyWith(port: second.ownPort)), 'the host to be saved');
      first.drop();
      await shell.until(() => shell.shows('filesReconnect'), 'the drop to show');
      await tester.tap(shell.key('filesReconnect'));
      await shell.until(() => !shell.shows('filesReconnect') && folder.evaluate().isNotEmpty, 'the files again');
      expect((first.accepted, second.accepted), (2, 0));
      browserIn(tester).disconnect();
      await shell.settle();
    });
  });
}
